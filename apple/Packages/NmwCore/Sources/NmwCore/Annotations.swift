//
//  Annotations.swift
//  NmwCore
//
//  Highlights and side notes (spec §3.6). They live outside the note, in
//  `.nmw/annotations/<note path>.json`, so the Markdown stays plain. Each one
//  is anchored by a text quote with some context around it (the W3C "text
//  quote selector") plus the last known offset, so it survives edits made here
//  or in another app.
//

import Foundation

/// Where a highlight sits in a note's text. Offsets are UTF-16, as in `NSRange`.
public struct TextAnchor: Codable, Hashable, Sendable {
    public var quote: String
    public var prefix: String
    public var suffix: String
    /// Where the quote started when the anchor was last resolved (a hint, not the truth).
    public var offset: Int

    public static let contextLength = 32

    public init(quote: String, prefix: String, suffix: String, offset: Int) {
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.offset = offset
    }

    /// The anchor for `range` of `text`; nil when the range is empty or outside it.
    public init?(range: NSRange, in text: String) {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
        let before = max(0, range.location - Self.contextLength)
        let after = min(ns.length, NSMaxRange(range) + Self.contextLength)
        self.init(quote: ns.substring(with: range),
                  prefix: ns.substring(with: NSRange(location: before, length: range.location - before)),
                  suffix: ns.substring(with: NSRange(location: NSMaxRange(range), length: after - NSMaxRange(range))),
                  offset: range.location)
    }

    /// Where the quote is in `text` now, or nil when it is gone (the highlight is orphaned).
    /// Among several occurrences the one whose surroundings match best wins, then the closest to `offset`.
    public func resolve(in text: String) -> NSRange? {
        let ns = text as NSString
        guard !quote.isEmpty, ns.length >= quote.utf16.count else { return nil }
        var best: (range: NSRange, score: Int, distance: Int)?
        var search = NSRange(location: 0, length: ns.length)
        while search.length >= quote.utf16.count {
            let found = ns.range(of: quote, options: [.literal], range: search)
            guard found.location != NSNotFound else { break }
            let candidate = (range: found, score: contextScore(at: found, in: ns), distance: abs(found.location - offset))
            if best == nil || candidate.score > best!.score
                || (candidate.score == best!.score && candidate.distance < best!.distance) {
                best = candidate
            }
            let next = found.location + 1
            search = NSRange(location: next, length: ns.length - next)
        }
        return best?.range
    }

    /// How many characters of the stored prefix and suffix agree with the text around `range`.
    private func contextScore(at range: NSRange, in ns: NSString) -> Int {
        let before = ns.substring(to: range.location)
        let after = ns.substring(from: NSMaxRange(range))
        return Self.commonSuffix(before, prefix) + Self.commonPrefix(after, suffix)
    }

    private static func commonPrefix(_ a: String, _ b: String) -> Int {
        zip(a.utf16, b.utf16).prefix { $0 == $1 }.count
    }

    private static func commonSuffix(_ a: String, _ b: String) -> Int {
        zip(a.utf16.reversed(), b.utf16.reversed()).prefix { $0 == $1 }.count
    }
}

/// One highlight, with an optional side note.
public struct Annotation: Codable, Identifiable, Hashable, Sendable {
    public static let colorCount = 4

    public var id: String
    /// Index into the theme's highlight colors (`0..<colorCount`).
    public var color: Int
    public var comment: String
    public var created: Date
    public var modified: Date
    public var anchor: TextAnchor

    public init(id: String = UUID().uuidString, color: Int = 0, comment: String = "",
                anchor: TextAnchor, now: Date = Date()) {
        self.id = id
        self.color = color
        self.comment = comment
        self.created = now
        self.modified = now
        self.anchor = anchor
    }
}

extension Array where Element == Annotation {
    /// Each annotation's current range; nil for the ones that can't be found. Moves the anchors along
    /// (offset and context follow the text) so the next resolve starts from where things are now.
    public mutating func reanchor(in text: String) -> [String: NSRange] {
        var ranges: [String: NSRange] = [:]
        for index in indices {
            guard let range = self[index].anchor.resolve(in: text),
                  let fresh = TextAnchor(range: range, in: text) else { continue }
            self[index].anchor = fresh
            ranges[self[index].id] = range
        }
        return ranges
    }
}

/// The notebook's annotation files, `.nmw/annotations/<note path>.json`.
public struct AnnotationStore: Sendable {
    public let notebook: Notebook
    public var folder: URL { notebook.root.appending(path: ".nmw/annotations", directoryHint: .isDirectory) }

    public init(notebook: Notebook) {
        self.notebook = notebook
    }

    private struct File: Codable {
        var version = 1
        var annotations: [Annotation]
    }

    public func url(for note: NotebookPath) -> URL {
        folder.appending(path: note.rawValue + ".json", directoryHint: .notDirectory)
    }

    public func load(_ note: NotebookPath) -> [Annotation] {
        guard let data = try? Data(contentsOf: url(for: note)),
              let file = try? Self.decoder.decode(File.self, from: data) else { return [] }
        return file.annotations
    }

    /// Writes the note's annotations; an empty list removes the file (and empty folders above it).
    public func save(_ annotations: [Annotation], for note: NotebookPath) throws {
        let url = url(for: note)
        guard !annotations.isEmpty else { return remove(note) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(File(annotations: annotations)).write(to: url, options: .atomic)
    }

    public func remove(_ note: NotebookPath) {
        try? FileManager.default.removeItem(at: url(for: note))
        pruneEmptyFolders(above: url(for: note).deletingLastPathComponent())
    }

    /// Follows a renamed or moved note (or folder: pass its path, everything under it goes along).
    public func move(from old: NotebookPath, to new: NotebookPath) {
        let fm = FileManager.default
        for (source, target) in [(url(for: old), url(for: new)),
                                 (folder.appending(path: old.rawValue, directoryHint: .isDirectory),
                                  folder.appending(path: new.rawValue, directoryHint: .isDirectory))]
        where fm.fileExists(atPath: source.path) {
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: source, to: target)
            pruneEmptyFolders(above: source.deletingLastPathComponent())
        }
    }

    // MARK: Trash

    /// Where a trashed note's (or folder's) annotations wait, by the item's name in `.nmw/trash/`.
    private var stash: URL { notebook.root.appending(path: ".nmw/trash/.annotations", directoryHint: .isDirectory) }

    /// Takes the annotations of `path` (a note, or a folder with everything in it) along into the trash.
    public func trash(_ path: NotebookPath, as trashName: String) {
        let fm = FileManager.default
        for (source, name) in [(url(for: path), trashName + ".json"),
                               (folder.appending(path: path.rawValue, directoryHint: .isDirectory), trashName)]
        where fm.fileExists(atPath: source.path) {
            try? fm.createDirectory(at: stash, withIntermediateDirectories: true)
            try? fm.removeItem(at: stash.appending(path: name))
            try? fm.moveItem(at: source, to: stash.appending(path: name))
            pruneEmptyFolders(above: source.deletingLastPathComponent())
        }
    }

    /// Brings a restored item's annotations back to where it landed.
    public func restore(trashName: String, to path: NotebookPath) {
        let fm = FileManager.default
        for (source, target) in [(stash.appending(path: trashName + ".json"), url(for: path)),
                                 (stash.appending(path: trashName), folder.appending(path: path.rawValue, directoryHint: .isDirectory))]
        where fm.fileExists(atPath: source.path) {
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: source, to: target)
        }
    }

    /// Drops stashed annotations whose trash item is gone (deleted, emptied or purged).
    public func pruneStash(keeping trashNames: Set<String>) {
        let fm = FileManager.default
        for entry in (try? fm.contentsOfDirectory(atPath: stash.path)) ?? [] {
            let name = entry.hasSuffix(".json") ? String(entry.dropLast(5)) : entry
            if !trashNames.contains(name) { try? fm.removeItem(at: stash.appending(path: entry)) }
        }
        if (try? fm.contentsOfDirectory(atPath: stash.path))?.isEmpty == true { try? fm.removeItem(at: stash) }
    }

    /// Copies a note's annotations to another notebook (a note moved there) and removes them here.
    public func transfer(_ path: NotebookPath, to other: AnnotationStore, as newPath: NotebookPath) {
        let list = load(path)
        guard !list.isEmpty else { return }
        try? other.save(list, for: newPath)
        remove(path)
    }

    private func pruneEmptyFolders(above start: URL) {
        var dir = start
        let fm = FileManager.default
        while dir.path.count > folder.path.count, dir.path.hasPrefix(folder.path),
              (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
            try? fm.removeItem(at: dir)
            dir = dir.deletingLastPathComponent()
        }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
