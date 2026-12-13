//
//  AnnotationViews.swift
//  NmwUI
//
//  Highlights and side notes (spec §3.6): the margin column of notes next to their highlights, the
//  popover that edits one, the list in the inspector, and the review export.
//

import MarkdownEngine
import NmwCore
import SwiftUI
import UniformTypeIdentifiers

/// Which highlight's popover is open.
struct EditingAnnotation: Identifiable, Equatable {
    let id: String
}

// MARK: - Margin

/// Places each child at its `desiredY`, pushed down so none overlap.
private struct MarginLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var bottom = bounds.minY
        for subview in subviews.sorted(by: { $0[DesiredY.self] < $1[DesiredY.self] }) {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let y = max(bounds.minY + subview[DesiredY.self], bottom)
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
            bottom = y + size.height + spacing
        }
    }
}

private struct DesiredY: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// The side notes, each beside its highlight; follows scrolling.
struct AnnotationMargin: View {
    let annotations: NoteAnnotations
    let controller: MarkdownEditorController
    @Binding var editing: EditingAnnotation?

    var body: some View {
        // Read, so the cards move when the editor scrolls or relays out.
        let _ = controller.highlightRevision
        // Only the notes whose highlight is on screen, each beside it.
        GeometryReader { geo in
            MarginLayout {
                ForEach(annotations.items.filter { !$0.comment.isEmpty }) { item in
                    if let frame = controller.frame(ofHighlight: item.id), frame.maxY > 0, frame.minY < geo.size.height {
                        AnnotationCard(item: item) { editing = EditingAnnotation(id: item.id) }
                            .layoutValue(key: DesiredY.self, value: frame.minY)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 220)
        .clipped()
    }
}

private struct AnnotationCard: View {
    let item: Annotation
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Text(item.comment)
                .font(.callout)
                .lineLimit(8)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(NoteAnnotations.color(NoteAnnotations.sideNoteColor)).frame(width: 3).padding(.vertical, 6)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Editing one highlight

struct AnnotationEditor: View {
    let annotations: NoteAnnotations
    let id: String
    let done: () -> Void
    @State private var comment = ""
    @State private var loaded = false
    @FocusState private var focused: Bool

    var body: some View {
        if let item = annotations.annotation(id) {
            VStack(alignment: .leading, spacing: 10) {
                Text(item.anchor.quote)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextEditor(text: $comment)
                    .font(.body)
                    .frame(height: 100)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: comment) { _, new in if loaded { annotations.update(id, comment: new) } }
                HStack {
                    Spacer()
                    Button(role: .destructive) { annotations.remove(id); done() } label: { Image(systemName: "trash") }
                        .help("Remove Highlight")
                    Button("Done", action: done).keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(12)
            // A fixed width: a popover sizes itself from its content, and without one it came up
            // a few points wide with the quote cut to "— Pr…".
            .frame(width: 292)
            .onAppear { comment = item.comment; loaded = true }
            // A popover doesn't focus its field by itself, and typing then went into the note behind it
            // (and, with a highlight there, crashed). A beat for the presentation to finish first.
            .task {
                try? await Task.sleep(for: .milliseconds(200))
                focused = true
            }
        }
    }
}

// MARK: - Inspector section

struct AnnotationSection: View {
    let annotations: NoteAnnotations
    let controller: MarkdownEditorController?
    let onExport: () -> Void
    var onOpen: (String) -> Void

    var body: some View {
        Section("Highlights") {
            if annotations.items.isEmpty {
                Text("Select text and choose Highlight").foregroundStyle(.secondary)
            }
            ForEach(annotations.items.filter { annotations.ranges[$0.id] != nil }) { item in
                Button { reveal(item) } label: { row(item) }.buttonStyle(.plain)
            }
            let orphans = annotations.orphans
            if !orphans.isEmpty {
                Text("Not found in the text").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(orphans) { item in
                    row(item)
                        .contextMenu {
                            Button("Attach to Selection") { reattach(item) }
                            Button("Remove", role: .destructive) { annotations.remove(item.id) }
                        }
                }
            }
            if !annotations.items.isEmpty {
                Button("Export Highlights…", systemImage: "square.and.arrow.up", action: onExport)
            }
        }
    }

    private func row(_ item: Annotation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(NoteAnnotations.color(NoteAnnotations.sideNoteColor)).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.anchor.quote).lineLimit(2)
                if !item.comment.isEmpty {
                    Text(item.comment).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private func reveal(_ item: Annotation) {
        guard let range = annotations.ranges[item.id] else { return }
        controller?.reveal(NSRange(location: range.location, length: 0))
        onOpen(item.id)
    }

    private func reattach(_ item: Annotation) {
        guard let controller, let range = controller.selectedRange, range.length > 0, let text = controller.text else { return }
        annotations.reattach(item.id, to: range, in: text)
        controller.highlights = annotations.highlights
    }
}

// MARK: - Export

struct HighlightsDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct ExportHighlightsSheet: View {
    let annotations: NoteAnnotations
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nmw.export.commentedOnly") private var commentedOnly = false
    @AppStorage("nmw.export.anchors") private var includeAnchors = false
    @State private var saving = false

    private var markdown: String {
        AnnotationExport.markdown(title: String(localized: "Highlights: \(title)"), text: text, annotations: annotations.items,
                                  options: .init(commentedOnly: commentedOnly, showColors: false, includeAnchors: includeAnchors),
                                  colorNames: NoteAnnotations.colorNames)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Highlights").font(.headline)
            Toggle("Only highlights with a side note", isOn: $commentedOnly)
            Toggle("Include raw anchors for matching", isOn: $includeAnchors)
            Text("Anchors are added as hidden comments with the quoted text and its surroundings, so a script can find each passage again.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Copy") {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown, forType: .string)
                    #else
                    UIPasteboard.general.string = markdown
                    #endif
                    dismiss()
                }
                Button("Save…") { saving = true }
                ShareLink(item: markdown)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340)
        .fileExporter(isPresented: $saving, document: HighlightsDocument(text: markdown), contentType: UTType("net.daringfireball.markdown") ?? .plainText,
                      defaultFilename: "\(title) – Highlights.md") { _ in dismiss() }
    }
}
