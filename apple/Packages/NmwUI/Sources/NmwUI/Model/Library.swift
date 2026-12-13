//
//  Library.swift
//  NmwUI
//
//  The notebooks the user added (folders, remembered as security-scoped
//  bookmarks so they reopen inside the sandbox), the open sessions, and
//  where an opened `.md` file goes: into its notebook, or a standalone window.
//

import Foundation
import NmwCore
import Observation
#if os(macOS)
import AppKit
#endif

@MainActor
@Observable
public final class Library {

    public struct Entry: Identifiable, Hashable, Sendable {
        public let id: String
        public let url: URL
        public var name: String { url.lastPathComponent }
    }

    public private(set) var entries: [Entry] = []
    public var selectedID: String? {
        didSet { defaults.set(selectedID, forKey: Keys.selected) }
    }
    /// Files to open in their own window (outside every notebook).
    public var pendingStandaloneFiles: [URL] = []
    public private(set) var errorMessage: String?

    @ObservationIgnored private var sessions: [String: NotebookSession] = [:]
    @ObservationIgnored private var bookmarks: [String: Data] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storage: URL?

    private enum Keys {
        static let bookmarks = "nmw.notebookBookmarks"
        static let selected = "nmw.selectedNotebook"
    }

    /// - Parameter storage: base folder for indexes and caches; nil keeps
    ///   indexes in memory (tests).
    public init(defaults: UserDefaults = .standard, storage: URL? = Library.defaultStorage) {
        self.defaults = defaults
        self.storage = storage
        for data in defaults.array(forKey: Keys.bookmarks) as? [Data] ?? [] {
            if let url = Self.resolve(data) { register(url, bookmark: data) }
        }
        let saved = defaults.string(forKey: Keys.selected)
        selectedID = entries.contains { $0.id == saved } ? saved : entries.first?.id
        #if DEBUG
        // Screenshots (site, App Store): `-NmwOpenNotebook <path>` opens a
        // folder without the folder picker. A path relative to the app's
        // Documents folder works in the simulator.
        if let path = defaults.string(forKey: "NmwOpenNotebook") {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            let url = path.hasPrefix("/") ? URL(filePath: path) : documents?.appending(path: path)
            if let url { _ = add(folder: url) }
        }
        #endif
    }

    public nonisolated static var defaultStorage: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "nmw", directoryHint: .isDirectory)
    }

    public var selectedSession: NotebookSession? { selectedID.flatMap(session(for:)) }

    /// Adds a folder picked by the user (and selects it).
    @discardableResult
    public func add(folder url: URL) -> Entry? {
        _ = url.startAccessingSecurityScopedResource()
        let notebook = Notebook(root: url)
        if let existing = entries.first(where: { $0.id == notebook.localID }) {
            selectedID = existing.id
            return existing
        }
        guard let data = Self.bookmark(for: url) else {
            errorMessage = String(localized: "Couldn’t remember access to “\(url.lastPathComponent)”.")
            return nil
        }
        let entry = register(url, bookmark: data)
        persist()
        selectedID = entry.id
        return entry
    }

    public func remove(_ entry: Entry) {
        sessions.removeValue(forKey: entry.id)?.stop()
        entries.removeAll { $0.id == entry.id }
        bookmarks[entry.id] = nil
        entry.url.stopAccessingSecurityScopedResource()
        persist()
        if selectedID == entry.id { selectedID = entries.first?.id }
        Integration.shared.notebookRemoved(entry.id)
    }

    /// The session for a notebook, opened (and started) on first use.
    public func session(for id: String) -> NotebookSession? {
        if let session = sessions[id] { return session }
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        let notebook = Notebook(root: entry.url)
        do {
            let session = try NotebookSession(
                notebook: notebook,
                indexURL: storage?.appending(path: "index/\(notebook.localID).sqlite"),
                cacheFolder: (storage ?? FileManager.default.temporaryDirectory).appending(path: "previews/\(notebook.localID)")
            )
            sessions[id] = session
            session.onIndexChange = { [weak session] changes, initial in
                if let session { Integration.shared.indexDidChange(session, changes, initial: initial) }
            }
            Task { await session.start() }
            return session
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Opens a `.md` file from Finder / Files: in its notebook if it's in
    /// one the library knows, otherwise standalone.
    /// `viewerOnly`: skip the notebook lookup (a Finder double-click on the Mac opens just the note).
    public func open(file url: URL, viewerOnly: Bool = false) {
        for entry in entries where !viewerOnly {
            if let path = Notebook(root: entry.url).path(for: url), let session = session(for: entry.id) {
                selectedID = entry.id
                session.scope = .folder(path.parent)
                session.selection = path
                return
            }
        }
        _ = url.startAccessingSecurityScopedResource()
        if !pendingStandaloneFiles.contains(url) { pendingStandaloneFiles.append(url) }
    }

    #if os(macOS)
    private let launchDate = Date()

    /// Launched by opening a file: keeps the notebook window invisible from the moment it's created until
    /// the note's window is up (then `openFromFinder` closes it), so it never flashes. If no note window
    /// shows up within 4 s, the notebook window is brought back.
    public func hideNotebookWindowsForFileLaunch() {
        Task { @MainActor in
            for _ in 0..<400 {
                let windows = NSApp.windows
                if windows.contains(where: { $0.identifier?.rawValue.hasPrefix(NmwScenes.standaloneWindowID) == true && $0.isVisible }) { return }
                for w in windows where w.identifier?.rawValue.hasPrefix("main") == true { w.alphaValue = 0 }
                try? await Task.sleep(for: .milliseconds(10))
            }
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("main") == true { w.alphaValue = 1 }
        }
    }

    /// Finder double-click on a `.md` file: just the note's window. On a cold launch the notebook window
    /// is closed once the note is up (the note window is opened by the notebook window's view).
    public func openFromFinder(_ url: URL) {
        open(file: url, viewerOnly: true)
        guard Date().timeIntervalSince(launchDate) < 5 else { return }
        func isID(_ w: NSWindow, _ id: String) -> Bool { w.identifier?.rawValue.hasPrefix(id) == true }
        Task { @MainActor in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(100))
                guard NSApp.windows.contains(where: { isID($0, NmwScenes.standaloneWindowID) && $0.isVisible }) else { continue }
                for w in NSApp.windows where isID(w, "main") { w.close() }
                return
            }
        }
    }
    #endif

    /// Moves a note to another notebook in the library (into `folder` there),
    /// with the attachments it links to in its attachment folder. Links from
    /// other notes to it aren't changed (they break; the UI warns first).
    @discardableResult
    public func move(_ path: NotebookPath, from source: NotebookSession, toNotebook id: String,
                     folder: NotebookPath? = nil) async throws -> NotebookPath {
        guard let target = session(for: id), target.notebook != source.notebook else {
            throw CocoaError(.fileWriteUnknown)
        }
        let text = source.detach(path)
        let result = try NoteTransfer.move(path, from: source.notebook, fromConfig: source.config,
                                           to: target.notebook, toConfig: target.config, folder: folder, text: text)
        source.annotationStore.transfer(path, to: target.annotationStore, as: result.path)
        await source.reindex([path])
        await target.reindex([result.path] + result.attachments.compactMap(target.notebook.path(for:)))
        return result.path
    }

    /// Stops all sessions, saving open notes.
    public func shutdown() {
        for session in sessions.values { session.stop() }
    }

    // MARK: Bookmarks

    @discardableResult
    private func register(_ url: URL, bookmark: Data) -> Entry {
        let entry = Entry(id: Notebook(root: url).localID, url: url)
        if !entries.contains(entry) { entries.append(entry) }
        bookmarks[entry.id] = bookmark
        return entry
    }

    private func persist() {
        defaults.set(entries.compactMap { bookmarks[$0.id] }, forKey: Keys.bookmarks)
    }

    private static func bookmark(for url: URL) -> Data? {
        #if os(macOS)
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    private static func resolve(_ data: Data) -> URL? {
        var stale = false
        #if os(macOS)
        let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        #else
        let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #endif
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }
}
