//
//  NoteEditorView.swift
//  NmwUI
//
//  The editor for one note (notebook or standalone): the engine view bound
//  to a `NoteEditorModel`, plus the conflict and error bars and the
//  "Link to Note" picker (⌘L, or typing `[[`).
//

import MarkdownEngine
import NmwCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NoteEditorView: View {
    @Bindable var model: NoteEditorModel
    let root: URL?
    let previews: LinkPreviewStore?
    var attachments = NotebookConfig.Attachments()
    /// Images or previews changed; restyles the editor.
    let version: Int
    /// Notes the "Link to Note" picker offers; nil hides the picker (standalone files).
    let linkableNotes: (() -> [NoteSummary])?
    let onLink: (LinkAction) -> Void
    let onStoredFiles: @MainActor @Sendable ([URL]) -> Void
    /// Notes linking here, for the inspector; nil for standalone files.
    var backlinks: (() -> [NoteSummary])? = nil
    var onOpenNote: (NotebookPath) -> Void = { _ in }
    /// Shows the note without allowing edits (Recently Deleted).
    var readOnly = false
    /// Where links and images resolve from, when that isn't the file's own
    /// place (a trashed note: where it was).
    var linkBase: URL? = nil
    /// Reading mode (Mac, iPad): the owner hides its columns; nil where there are none (standalone files).
    var reading: Binding<Bool>? = nil
    /// Full screen (iPad): only the note, the sidebar and list hidden, still editing; nil where there are no columns.
    var fullScreen: Binding<Bool>? = nil
    /// Called with the editor's controller when it appears (the palette's format commands).
    var onController: ((MarkdownEditorController) -> Void)? = nil
    /// An extra bar above the text (e.g. the standalone folder-access prompt).
    var banner: AnyView? = nil

    @State private var controller = MarkdownEditorController()
    @State private var showingLinkPicker = false
    @State private var editingAnnotation: EditingAnnotation?
    /// `showsMargin`, a beat later: the margin narrows the editor, and doing that in the same pass as
    /// the first side note's highlight crashed UIKit's text layout (iPad).
    @State private var marginShown = false
    @State private var exportingHighlights = false
    @AppStorage("nmw.showsSideNotes") private var showsSideNotes = true
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    /// A typed `[[` whose note picker is showing.
    @State private var linkCompletion: LinkCompletion?
    @AppStorage("nmw.showsInspector") private var showsInspector = false
    @AppStorage(EditorMode.key) private var defaultMode = EditorMode.formatted
    /// This note's mode while it's open; nil follows the setting.
    @State private var mode: EditorMode?

    private var effectiveMode: EditorMode { mode ?? defaultMode }
    /// Formatting needs an editable, loaded note.
    private var canFormat: Bool { model.isLoaded && model.errorMessage == nil && !readOnly }

    private var context: NoteContext { NoteContext(noteURL: linkBase ?? model.url, root: root, previews: previews, attachments: attachments) }

    @AppStorage(ChecklistSettings.movesCheckedKey) private var movesCheckedToBottom = false

    private var configuration: MarkdownEditorConfiguration {
        var configuration = EditorSetup.configuration(for: context, version: version, mode: effectiveMode == .source ? .source : .formatted)
        // Round, accent-colored checkboxes, as in Notes.
        configuration.checkbox.shape = .circle
        configuration.checkbox.movesCheckedToBottom = movesCheckedToBottom
        #if os(iOS)
        // Bigger boxes for fingers (the tap target around them is 44 pt).
        configuration.checkbox.sizeFromFontHeightFactor = 1.5
        configuration.checkbox.sizeFromMarkerWidthFactor = 1.7
        #endif
        return configuration
    }

    private var annotations: NoteAnnotations? { readOnly ? nil : model.annotations }

    /// The margin of side notes shows beside the text where there's room for it.
    private var showsMargin: Bool {
        guard let annotations, showsSideNotes, annotations.items.contains(where: { !$0.comment.isEmpty }) else { return false }
        #if os(iOS)
        return sizeClass == .regular
        #else
        return true
        #endif
    }

    private var editor: some View {
        NativeTextViewWrapper(
            text: $model.text,
            configuration: configuration,
            fontName: EditorAppearance.shared.fontName,
            fontSize: EditorAppearance.shared.fontSize,
            documentId: model.documentID,
            isEditable: model.isLoaded && model.errorMessage == nil && !readOnly,
            controller: controller,
            onPasteImage: EditorSetup.pasteHandler(for: context, stored: onStoredFiles),
            onDropFiles: EditorSetup.dropHandler(for: context, stored: onStoredFiles),
            onLinkClick: { destination in onLink(LinkAction.classify(destination, in: context)) }
        )
        // Here, before the bars: the caret rect is in the editor view's own coordinates.
        .popover(isPresented: linkCompletionShown,
                 attachmentAnchor: .rect(.rect(linkCompletion?.caretRect ?? .zero)), arrowEdge: .bottom) {
            if let linkableNotes {
                NotePicker(prompt: "Link to note…", notes: linkableNotes(), onTypedClose: { completeLink(typed: $0) }) { note in
                    completeLink(with: note)
                }
                #if os(iOS)
                .presentationDetents([.medium, .large])
                #endif
            }
        }
        .onChange(of: model.text) { old, new in offerLinkCompletion(old: old, new: new) }
        .onChange(of: showsMargin, initial: true) { _, on in
            if on { DispatchQueue.main.async { marginShown = true } } else { marginShown = false }
        }
        // The side note of a highlight: from a click in the text or a card in the margin.
        .popover(item: $editingAnnotation, attachmentAnchor: highlightAnchor) { editing in
            if let annotations {
                AnnotationEditor(annotations: annotations, id: editing.id) { editingAnnotation = nil }
                    #if os(iOS)
                    .presentationCompactAdaptation(.popover)
                    #endif
            }
        }
    }

    private var highlightAnchor: PopoverAttachmentAnchor {
        guard let id = editingAnnotation?.id, let frame = controller.frame(ofHighlight: id) else { return .rect(.bounds) }
        return .rect(.rect(frame))
    }

    var body: some View {
        HStack(spacing: 0) {
            editor
            if marginShown, showsMargin, let annotations {
                AnnotationMargin(annotations: annotations, controller: controller, editing: $editingAnnotation)
            }
        }
        .sheet(isPresented: $exportingHighlights) {
            if let annotations { ExportHighlightsSheet(annotations: annotations, title: shareTitle, text: controller.text ?? model.text) }
        }
        .onChange(of: model.textReplacements) { settleHighlights() }
        .onChange(of: model.isLoaded) { settleHighlights() }
        // Removing a side note (the popover's trash, the list) takes its highlight off the text too.
        .onChange(of: annotations?.items.map(\.id) ?? []) { controller.highlights = annotations?.highlights ?? [] }
        // Bars above the text (conflict, errors, folder access).
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let banner { banner }
                if model.conflict != nil { ConflictBar(model: model) }
                if let message = model.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.yellow.opacity(0.15))
                }
            }
            .background(.bar)
        }
        #if os(iOS)
        // Notes-style formatting bar above the keyboard while editing.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controller.isEditingAnything, model.isLoaded {
                FormatBar(controller: controller,
                          attach: EditorSetup.dropHandler(for: context, stored: onStoredFiles))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: controller.isEditingAnything)
        #endif
        // The theme's page color fills the whole pane, under the toolbar and bars too.
        .background {
            if let page = EditorAppearance.shared.background(forSource: effectiveMode == .source) {
                page.ignoresSafeArea()
            }
        }
        .inspector(isPresented: $showsInspector) {
            NoteInspector(text: model.text, backlinks: backlinks?(), onHeading: { controller.reveal($0.range) },
                          onOpenNote: onOpenNote, controller: controller, annotations: annotations,
                          onExportHighlights: { exportingHighlights = true },
                          onOpenHighlight: { editingAnnotation = EditingAnnotation(id: $0) })
                .inspectorColumnWidth(min: 200, ideal: 240, max: 360)
        }
        .toolbar {
            #if os(iOS)
            // As in Notes: the full-screen arrows by the note (iPad), Share, and the rest in a "…" menu.
            if let fullScreen, sizeClass == .regular {
                ToolbarItem(placement: .topBarLeading) {
                    Button { fullScreen.wrappedValue.toggle() } label: {
                        Label(fullScreen.wrappedValue ? "Exit Full Screen" : "Full Screen",
                              systemImage: fullScreen.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
            ToolbarItem {
                Button { share() } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(!model.isLoaded)
            }
            ToolbarItem {
                Menu {
                    Button("Find in Note", systemImage: "magnifyingglass") { controller.showFind() }
                    Button("Find and Replace", systemImage: "arrow.left.arrow.right") { controller.showFind(replacing: true) }
                    Menu("Highlight", systemImage: "highlighter") { highlightMenuItems }
                    // Out of the submenu: this is the way to hide the margin.
                    if annotations?.items.contains(where: { !$0.comment.isEmpty }) == true {
                        Toggle("Show Side Notes", systemImage: "text.bubble", isOn: $showsSideNotes)
                    }
                    if let reading, sizeClass == .regular {
                        Toggle("Reading Mode", systemImage: "book", isOn: reading)
                    }
                    Divider()
                    Button(effectiveMode == .source ? "Show Formatted" : "Show Markdown Source",
                           systemImage: effectiveMode == .source ? "doc.richtext" : "chevron.left.forwardslash.chevron.right") {
                        mode = effectiveMode == .source ? .formatted : .source
                    }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    Button(showsInspector ? "Hide Outline and Backlinks" : "Outline and Backlinks", systemImage: "sidebar.right") {
                        showsInspector.toggle()
                    }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    Divider()
                    // Text size, as in Safari's page menu: smaller, the size, larger.
                    let appearance = EditorAppearance.shared
                    ControlGroup {
                        Button("Smaller Text", systemImage: "textformat.size.smaller") { appearance.zoomOut() }
                            .disabled(!appearance.canZoomOut)
                        Button("\(Int(appearance.fontSize)) pt") { appearance.resetZoom() }
                        Button("Larger Text", systemImage: "textformat.size.larger") { appearance.zoomIn() }
                            .disabled(!appearance.canZoomIn)
                    }
                    .menuActionDismissBehavior(.disabled)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
            #else
            // Formatting, as in Notes' toolbar: Aa, checklist, table, attachments.
            if reading?.wrappedValue != true {
                ToolbarItemGroup {
                    MacFormatControls(controller: controller, canEdit: canFormat,
                                      attach: EditorSetup.dropHandler(for: context, stored: onStoredFiles))
                }
            }
            if let reading {
                ToolbarItem {
                    Toggle(isOn: reading) { Label("Reading Mode", systemImage: "book") }
                        .help(reading.wrappedValue ? "Exit Reading Mode (⌃⌘R)" : "Reading Mode (⌃⌘R)")
                }
            }
            ToolbarItem {
                Menu { highlightMenuItems } label: { Label("Highlight", systemImage: "highlighter") }
                    .help("Highlight (⇧⌘Y) or add a side note (⌃⌘M)")
            }
            ToolbarItem {
                Button { mode = effectiveMode == .source ? .formatted : .source } label: {
                    Label(effectiveMode == .source ? "Show Formatted" : "Show Markdown Source",
                          systemImage: effectiveMode == .source ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .help(effectiveMode == .source ? "Show Formatted (⇧⌘M)" : "Show Markdown Source (⇧⌘M)")
            }
            ToolbarItem {
                Button { showsInspector.toggle() } label: { Label("Outline and Backlinks", systemImage: "sidebar.right") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help("Outline and Backlinks (⌥⌘I)")
            }
            ToolbarItem {
                ShareLink(item: NoteShareItem(title: shareTitle, makeExporter: { makeExporter() }),
                          preview: SharePreview(shareTitle)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.isLoaded)
                .help("Share")
            }
            #endif
        }
        .focusedSceneValue(\.noteExport, NoteExportCommands(noteURL: model.url, run: run))
        .onReceive(NotificationCenter.default.publisher(for: .nmwExportNote)) { note in
            guard note.object as? MarkdownEditorController === controller,
                  let raw = note.userInfo?["action"] as? String, let action = NoteExportAction(rawValue: raw) else { return }
            run(action)
        }
        .task(id: model.url) { if !model.isLoaded { await model.loadInBackground() } }
        .onAppear { onController?(controller); wireHighlights(); wireReadingPosition() }
        .onReceive(NotificationCenter.default.publisher(for: .nmwToggleSource)) { note in
            if note.object as? MarkdownEditorController === controller {
                mode = effectiveMode == .source ? .formatted : .source
            }
        }
        .onDisappear { model.flush() }
        .focusedSceneValue(\.noteEditor, controller)
        .focusedSceneValue(\.linkToNote, linkableNotes == nil ? nil : LinkToNoteAction(noteURL: model.url) { showingLinkPicker = true })
        .sheet(isPresented: $showingLinkPicker) {
            if let linkableNotes {
                NotePicker(prompt: "Link to note…", notes: linkableNotes()) { note in
                    showingLinkPicker = false
                    insertLink(to: note)
                }
            }
        }
    }

    // MARK: Reading position

    /// Remembers where the note was scrolled to (when the setting is on) and goes back there once the
    /// text is in the editor.
    private func wireReadingPosition() {
        let controller = controller, url = model.url
        var saving: Task<Void, Never>?
        var restoring = true
        controller.onScroll = {
            guard !restoring, ReadingPositions.isEnabled else { return }
            saving?.cancel()
            saving = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                ReadingPositions.set(controller.topVisibleCharacter, for: url)
            }
        }
        Task { @MainActor in
            for _ in 0..<40 where !(model.isLoaded && controller.isAttached && !(controller.text ?? "").isEmpty) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(200))
            if ReadingPositions.isEnabled, let character = ReadingPositions.position(for: url) {
                controller.scroll(toCharacter: character)
            }
            // Scrolls caused by the restore itself (and layout settling) aren't the reader's.
            try? await Task.sleep(for: .milliseconds(400))
            restoring = false
        }
    }

    // MARK: Highlights and side notes

    /// Re-finds the highlights in the text once the editor has taken it over (load, a change on disk).
    private func settleHighlights() {
        guard let annotations, model.isLoaded else { return }
        let controller = controller
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            annotations.reload(in: controller.text ?? model.text)
            controller.highlights = annotations.highlights
        }
    }

    private func wireHighlights() {
        guard let annotations else { return }
        let controller = controller
        controller.onHighlightClick = { id in editingAnnotation = EditingAnnotation(id: id) }
        controller.onHighlightsShifted = {
            annotations.editorMoved(controller.highlights, text: controller.text ?? "")
        }
        // Right-click on the Mac, the edit menu on iPhone and iPad: highlight in a color, or add a side note.
        controller.selectionMenu = {
            guard canFormat else { return [] }
            var entries = [EditorMenuEntry(title: String(localized: "Highlight"), systemImage: "highlighter") {
                controller.toggle(.mark)
            }]
            if annotations != nil {
                entries.append(EditorMenuEntry(title: String(localized: "Add Side Note"), systemImage: "text.bubble") {
                    highlightSelection(color: NoteAnnotations.sideNoteColor)
                })
            }
            return entries
        }
        settleHighlights()
    }

    /// Highlights the selection and opens its side note.
    private func highlightSelection(color: Int, editing: Bool = true) {
        guard let annotations, canFormat, let range = controller.selectedRange, range.length > 0,
              let text = controller.text,
              let item = annotations.add(range: range, in: text, color: color) else { return }
        controller.highlights = annotations.highlights
        if editing { editingAnnotation = EditingAnnotation(id: item.id) }
    }

    @ViewBuilder private var highlightMenuItems: some View {
        Button("Highlight", systemImage: "highlighter") { controller.toggle(.mark) }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(!canFormat)
        if annotations != nil {
            Button("Add Side Note", systemImage: "text.bubble") { highlightSelection(color: NoteAnnotations.sideNoteColor) }
                .keyboardShortcut("m", modifiers: [.command, .control])
                .disabled(!canFormat)
        }
        if annotations != nil {
            Divider()
            #if os(macOS)
            // On iOS the switch sits in the "…" menu itself, next to this submenu.
            Toggle("Show Side Notes", isOn: $showsSideNotes)
            #endif
            Button("Export Side Notes…", systemImage: "square.and.arrow.up") { exportingHighlights = true }
                .disabled(annotations?.items.isEmpty ?? true)
        }
    }

    // MARK: Print, PDF, Share

    private var shareTitle: String { model.shareTitle }

    private func makeExporter() -> NoteExporter {
        NoteExporter(markdown: model.text, title: shareTitle, context: context)
    }

    private func share(anchor: ShareAnchorView? = nil) {
        NoteSharing.share(makeExporter(), anchor: anchor)
    }

    private func run(_ action: NoteExportAction) {
        let exporter = makeExporter()
        switch action {
        case .share: NoteSharing.share(exporter)
        #if os(macOS)
        case .print: Task { await exporter.print(in: NSApp.keyWindow) }
        case .exportPDF: Task { await exporter.exportPDF(in: NSApp.keyWindow) }
        #else
        case .print: Task { await exporter.print() }
        case .exportPDF: NoteSharing.share(exporter)
        #endif
        }
    }

    private func insertLink(to note: NoteSummary) {
        guard let link = link(to: note) else { return }
        controller.insertText(link, actionName: String(localized: "Link to Note"))
        controller.focus()
    }

    private func link(to note: NoteSummary) -> String? {
        guard let root else { return nil }
        return NoteLinkCompletion.markdownLink(title: note.title, from: model.url, to: note.path.url(in: root))
    }

    // MARK: `[[` completion

    struct LinkCompletion: Equatable {
        /// Where the `[[` starts (UTF-16).
        let anchor: Int
        /// The caret when it was typed, for the popover's arrow.
        let caretRect: CGRect
    }

    private var linkCompletionShown: Binding<Bool> {
        Binding(get: { linkCompletion != nil }, set: { shown in
            // Dismissed (Escape, a click outside): the `[[` stays as typed.
            if !shown, linkCompletion != nil {
                linkCompletion = nil
                refocusEditor()
            }
        })
    }

    /// Opens the note picker when the edit just made typed `[[` (text grows by
    /// typing; loads, undo and deletions don't open it).
    private func offerLinkCompletion(old: String, new: String) {
        guard linkableNotes != nil, root != nil, !readOnly, linkCompletion == nil, !showingLinkPicker,
              controller.isEditing, new.utf16.count > old.utf16.count,
              let selection = controller.selectedRange, selection.length == 0,
              let anchor = NoteLinkCompletion.trigger(in: new, caret: selection.location) else { return }
        linkCompletion = LinkCompletion(anchor: anchor, caretRect: controller.caretRect ?? CGRect(x: 40, y: 40, width: 1, height: 16))
    }

    /// Replaces the typed `[[` (and its auto-closed `]]`) with a link to `note`.
    private func completeLink(with note: NoteSummary) {
        guard let completion = linkCompletion else { return }
        linkCompletion = nil
        if let link = link(to: note), let range = completionRange(completion) {
            controller.replace(range, with: link, actionName: String(localized: "Link to Note"))
        }
        refocusEditor()
    }

    /// `]]` typed in the picker: no link, the text stays as typed (`[[query]]`).
    private func completeLink(typed query: String) {
        guard let completion = linkCompletion else { return }
        linkCompletion = nil
        if let range = completionRange(completion) {
            controller.replace(range, with: "[[\(query)]]", actionName: "Typing")
        }
        refocusEditor()
    }

    private func completionRange(_ completion: LinkCompletion) -> NSRange? {
        let caret = max(controller.selectedRange?.location ?? 0, completion.anchor + 2)
        return NoteLinkCompletion.replacementRange(in: model.text, anchor: completion.anchor, caret: caret)
            ?? NoteLinkCompletion.replacementRange(in: model.text, anchor: completion.anchor, caret: completion.anchor + 2)
    }

    /// After the popover has gone, or the window keeps the picker's field focused.
    private func refocusEditor() {
        let controller = controller
        Task { @MainActor in controller.focus() }
    }
}

/// Outline (click to jump) and the notes linking here.
struct NoteInspector: View {
    let text: String
    /// nil hides the section (standalone files aren't indexed).
    let backlinks: [NoteSummary]?
    let onHeading: (NoteHeading) -> Void
    let onOpenNote: (NotebookPath) -> Void
    /// For the selection's word count; nil shows the note's only.
    var controller: MarkdownEditorController? = nil
    var annotations: NoteAnnotations? = nil
    var onExportHighlights: () -> Void = {}
    var onOpenHighlight: (String) -> Void = { _ in }

    var body: some View {
        List {
            if let annotations {
                AnnotationSection(annotations: annotations, controller: controller, onExport: onExportHighlights, onOpen: onOpenHighlight)
            }
            Section("Outline") {
                let headings = NoteOutline.headings(in: text)
                if headings.isEmpty {
                    Text("No headings").foregroundStyle(.secondary)
                }
                ForEach(headings) { heading in
                    Button { onHeading(heading) } label: {
                        Text(heading.title)
                            .font(heading.level == 1 ? .body.weight(.semibold) : .body)
                            .padding(.leading, CGFloat(max(0, heading.level - 1)) * 12)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let backlinks {
                Section("Backlinks") {
                    if backlinks.isEmpty {
                        Text("No notes link here").foregroundStyle(.secondary)
                    }
                    ForEach(backlinks) { note in
                        Button { onOpenNote(note.path) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(note.title).lineLimit(1)
                                Text(note.path.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            WordCountFooter(text: text, controller: controller)
        }
    }
}

/// The statistics of the whole note: redrawn only when the text changes, not with every caret move.
private struct DocumentCount: View, Equatable {
    let text: String
    var body: some View { Text(WordCountFooter.summary(TextStatistics(markdown: text))) }
}

/// The selection's statistics; the one part that follows the caret.
private struct SelectionCount: View {
    let text: String
    let controller: MarkdownEditorController
    var body: some View {
        if let range = Optional(controller.selection), range.length > 0, NSMaxRange(range) <= (text as NSString).length {
            Text("Selection: \(WordCountFooter.summary(TextStatistics(markdown: (text as NSString).substring(with: range))))")
        }
    }
}

/// Words and characters in the note, and in the selection when there is one.
/// Its own view: the selection changes with every caret move, and only the
/// selection's part should redraw for it.
struct WordCountFooter: View {
    let text: String
    let controller: MarkdownEditorController?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            DocumentCount(text: text)
            if let controller { SelectionCount(text: text, controller: controller) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    static func summary(_ stats: TextStatistics) -> String {
        String(localized: "\(stats.words) words") + " · " + String(localized: "\(stats.characters) characters")
    }
}

/// Shown when the file changed on disk while the editor had unsaved edits.
struct ConflictBar: View {
    let model: NoteEditorModel

    var body: some View {
        HStack(spacing: 12) {
            Label("This note changed on disk while you were editing it.", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .font(.callout)
            Spacer()
            Button("Keep Mine") { model.resolveConflict(.keepMine) }
            Button("Use Disk Version") { model.resolveConflict(.useDisk) }
            Button("Keep Both") { model.resolveConflict(.keepBoth) }
                .help("Saves your text and keeps the other version as a “(conflict …)” copy.")
        }
        .controlSize(.small)
        .padding(10)
        .background(.orange.opacity(0.15))
    }
}

/// Fuzzy picker over the notebook's notes: "Link to Note" (⌘L) and the quick switcher (⌘O).
struct NotePicker: View {
    let prompt: LocalizedStringKey
    let notes: [NoteSummary]
    /// Typing `]]` closes the picker with what was typed (the `[[` picker:
    /// the text stays a plain `[[…]]`).
    var onTypedClose: ((String) -> Void)? = nil
    let onPick: (NoteSummary) -> Void
    @State private var query = ""
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var matches: [NoteSummary] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(notes.prefix(50)) }
        return notes
            .compactMap { note in Self.score(q, note.title.lowercased(), note.path.rawValue.lowercased()).map { (note, $0) } }
            .sorted { $0.1 > $1.1 }
            .prefix(50)
            .map(\.0)
    }

    /// Subsequence match; consecutive and word-start hits score higher. Title beats path.
    static func score(_ query: String, _ title: String, _ path: String) -> Int? {
        func subsequence(_ text: String) -> Int? {
            var score = 0
            var index = text.startIndex
            var previousMatched = false
            for c in query {
                guard let found = text[index...].firstIndex(of: c) else { return nil }
                let atWordStart = found == text.startIndex || !text[text.index(before: found)].isLetter
                score += 1 + (previousMatched && found == index ? 3 : 0) + (atWordStart ? 2 : 0)
                previousMatched = true
                index = text.index(after: found)
            }
            return score
        }
        if let s = subsequence(title) { return s * 2 + (title.hasPrefix(query) ? 10 : 0) }
        return subsequence(path)
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($fieldFocused)
                .onSubmit { if let first = matches.first { onPick(first) } }
                .onChange(of: query) {
                    if let onTypedClose, query.hasSuffix("]]") { onTypedClose(String(query.dropLast(2))) }
                }
            Divider()
            List(matches) { note in
                Button { onPick(note) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title).lineLimit(1)
                        Text(note.path.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        #if os(macOS)
        .onExitCommand { dismiss() }
        #endif
        // A popover doesn't focus its field by itself; the keyboard should
        // come up right away on iOS too.
        .onAppear { fieldFocused = true }
    }
}

