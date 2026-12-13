//
//  NoteAnnotations.swift
//  NmwUI
//
//  The highlights and side notes of one open note (spec §3.6). They live in the notebook's
//  `.nmw/annotations/`, not in the Markdown. While the note is open the editor keeps the
//  highlights on their text (typing moves them); this model mirrors that into the anchors
//  it saves, and re-finds them from their anchors when the text is loaded or changed outside.
//

import Foundation
import MarkdownEngine
import NmwCore
import Observation
import SwiftUI

@MainActor
@Observable
public final class NoteAnnotations {
    /// Everything stored for the note, in creation order.
    public private(set) var items: [Annotation] = []
    /// Where each annotation is in the text now; the ones missing here are orphaned.
    public private(set) var ranges: [String: NSRange] = [:]

    public let store: AnnotationStore
    /// Follows renames and moves.
    public var path: NotebookPath
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loaded = false

    public init(store: AnnotationStore, path: NotebookPath) {
        self.store = store
        self.path = path
    }

    // MARK: Colors

    /// Side notes have one color, blue; plain highlights (`==text==` in the note) are yellow. The stored
    /// `color` field is kept for old files but isn't shown.
    public static let sideNoteColor = 2

    public static let colorNames = [String(localized: "Yellow"), String(localized: "Green"), String(localized: "Blue"), String(localized: "Pink")]

    public static func color(_ index: Int) -> Color { swiftUIColor(platformColor(index, alpha: 1)) }

    static func platformColor(_ index: Int, alpha: CGFloat = 0.38) -> PlatformColor {
        let rgb: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.82, 0.15), (0.4, 0.82, 0.45), (0.4, 0.68, 1), (1, 0.5, 0.72)]
        let c = rgb[min(max(index, 0), rgb.count - 1)]
        return PlatformColor(red: c.0, green: c.1, blue: c.2, alpha: alpha)
    }

    // MARK: Loading

    /// Reads the stored annotations and finds them in `text`; call when the note has loaded, and again when
    /// its text was replaced from outside the editor.
    public func reload(in text: String) {
        if !loaded { items = store.load(path); loaded = true }
        ranges = items.reanchor(in: text)
        scheduleSave()
    }

    /// What the editor should paint now.
    public var highlights: [EditorHighlight] {
        items.compactMap { a in
            ranges[a.id].map { EditorHighlight(id: a.id, range: $0, color: Self.platformColor(Self.sideNoteColor)) }
        }
    }

    public var orphans: [Annotation] { items.filter { ranges[$0.id] == nil } }

    public func annotation(_ id: String) -> Annotation? { items.first { $0.id == id } }

    // MARK: Editing

    /// Highlights `range` of `text`. Returns it, or nil for an empty selection.
    @discardableResult
    public func add(range: NSRange, in text: String, color: Int = NoteAnnotations.sideNoteColor, comment: String = "") -> Annotation? {
        guard let anchor = TextAnchor(range: range, in: text) else { return nil }
        let annotation = Annotation(color: color, comment: comment, anchor: anchor)
        items.append(annotation)
        ranges[annotation.id] = range
        scheduleSave()
        return annotation
    }

    public func update(_ id: String, color: Int? = nil, comment: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let color { items[index].color = color }
        if let comment { items[index].comment = comment }
        items[index].modified = Date()
        scheduleSave()
    }

    public func remove(_ id: String) {
        items.removeAll { $0.id == id }
        ranges[id] = nil
        scheduleSave()
    }

    /// Points an orphaned (or any) annotation at a new selection.
    public func reattach(_ id: String, to range: NSRange, in text: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), let anchor = TextAnchor(range: range, in: text) else { return }
        items[index].anchor = anchor
        items[index].modified = Date()
        ranges[id] = range
        scheduleSave()
    }

    /// The editor moved highlights (typing): follow them, and refresh the anchors. Annotations whose text
    /// was deleted are orphaned; they stay listed with their comment.
    public func editorMoved(_ highlights: [EditorHighlight], text: String) {
        let live = Dictionary(uniqueKeysWithValues: highlights.map { ($0.id, $0.range) })
        var changed = false
        for index in items.indices {
            let id = items[index].id
            if let range = live[id], let anchor = TextAnchor(range: range, in: text) {
                if ranges[id] != range { ranges[id] = range; changed = true }
                if items[index].anchor != anchor { items[index].anchor = anchor; changed = true }
            } else if ranges[id] != nil {
                ranges[id] = nil
                changed = true
            }
        }
        if changed { scheduleSave() }
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes now (note switch, window close).
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard loaded else { return }
        try? store.save(items, for: path)
    }
}

private func swiftUIColor(_ platform: PlatformColor) -> Color {
    #if os(macOS)
    Color(nsColor: platform)
    #else
    Color(uiColor: platform)
    #endif
}
