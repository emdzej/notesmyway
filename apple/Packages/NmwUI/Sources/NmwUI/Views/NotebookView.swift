//
//  NotebookView.swift
//  NmwUI
//
//  The three columns (spec §5): sidebar (notebooks, All / Pinned, folders,
//  tags), the note list, and the editor. iPhone collapses them to a stack.
//

import NmwCore
import SwiftUI

struct NotebookView: View {
    @Bindable var session: NotebookSession
    let library: Library
    let addNotebook: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var missingNote: NotebookPath?
    /// iPhone: which column shows (the sidebar unless a DEBUG launch option says otherwise).
    @State private var compactColumn: NavigationSplitViewColumn = Self.launchCompactColumn
    @State private var columnVisibility: NavigationSplitViewVisibility = Self.launchColumnVisibility
    /// The columns reading mode hides, put back when it ends (full screen or all of them).
    @State private var columnsBeforeReading: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            SidebarView(session: session, library: library, addNotebook: addNotebook)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } content: {
            Group {
                if session.scope == .trash { TrashListView(session: session) } else { NoteListView(session: session, library: library) }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            detail
        }
        .focusedSceneValue(\.notebookSession, session)
        #if DEBUG
        .task { await applyLaunchOptions() }
        #endif
        .overlay(alignment: .bottom) {
            if let fix = session.linkFix { LinkFixBanner(session: session, fix: fix).padding() }
        }
        .onChange(of: session.selection) { _, new in session.closeEditors(except: new) }
        // Reading mode is full screen plus hidden formatting; ending it puts back the columns it hid.
        .onChange(of: session.isReading) { _, reading in
            withAnimation {
                if reading {
                    #if os(iOS)
                    columnsBeforeReading = fullScreen.wrappedValue ? .detailOnly : .all
                    #else
                    // Not `.automatic`: on the Mac that's all columns (and restoring it hid the sidebar).
                    columnsBeforeReading = columnVisibility == .detailOnly ? .detailOnly : .all
                    #endif
                    columnVisibility = .detailOnly
                } else {
                    columnVisibility = columnsBeforeReading
                }
            }
        }
        // Bringing the sidebar back by hand (its toolbar button, ⌃⌘S, leaving full screen) ends reading mode.
        .onChange(of: columnVisibility) { _, new in
            if session.isReading, new != .detailOnly {
                columnsBeforeReading = new
                session.isReading = false
            }
        }
        #if os(macOS)
        .sheet(isPresented: $session.isShowingAppleNotesImport) { AppleNotesImportView(session: session) }
        #endif
        .sheet(isPresented: $session.isShowingObsidianImport) { ObsidianImportView(session: session) }
        .sheet(item: $session.problemReport) { report in
            if let client = SupportDesk.client { ReportProblemView(client: client, window: report.window) }
        }
        .sheet(isPresented: $session.isShowingPalette) {
            CommandPalette(session: session, library: library)
        }
        .sheet(isPresented: $session.isShowingSwitcher) {
            NotePicker(prompt: "Open note…", notes: (try? session.index.notes(sortedBy: .modified)) ?? []) { note in
                session.isShowingSwitcher = false
                session.scope = .all
                session.selection = note.path
            }
        }
        .alert("“\(missingNote?.stem ?? "")” doesn’t exist yet", isPresented: Binding(get: { missingNote != nil }, set: { if !$0 { missingNote = nil } })) {
            Button("Create Note") {
                if let path = missingNote { Task { try? await session.createMissingNote(at: path) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The link points to \(missingNote?.rawValue ?? ""). Create it there?")
        }
    }

    /// The editor's full-screen arrows (iPad): only the note, or all three columns.
    /// `.automatic` counts as full screen: the iPad opens with only the note.
    private var fullScreen: Binding<Bool> {
        Binding(get: { columnVisibility == .detailOnly || columnVisibility == .automatic },
                set: { on in withAnimation { columnVisibility = on ? .detailOnly : .all } })
    }

    private static var launchCompactColumn: NavigationSplitViewColumn {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "NmwCompactColumn") {
        case "content": return .content
        case "detail": return .detail
        default: return .sidebar
        }
        #else
        return .sidebar
        #endif
    }

    private static var launchColumnVisibility: NavigationSplitViewVisibility {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "NmwColumnVisibility") {
        case "doubleColumn": return .doubleColumn
        case "all": return .all
        default: break
        }
        #endif
        // All of them: `.automatic` opened the iPad on an empty note page and a lone sidebar button.
        return .all
    }

    #if DEBUG
    /// Screenshots: `-NmwScope all|pinned|folder:<path>|tag:<tag>` and
    /// `-NmwOpenNote <path in the notebook>`, applied once indexing is done;
    /// `-NmwSettingsPage general|appearance|themes` opens that Settings page;
    /// `-NmwReportProblem YES` opens Report a Problem once the note shows.
    /// (Settings such as `-nmw.theme paper` or `-nmw.showsInspector YES`
    /// work as launch arguments already.)
    private func applyLaunchOptions() async {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "NmwSettingsPage") != nil { session.isShowingSettings = true }
        guard defaults.string(forKey: "NmwScope") != nil || defaults.string(forKey: "NmwOpenNote") != nil else { return }
        for _ in 0..<50 where session.isIndexing || session.notes.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let scope = defaults.string(forKey: "NmwScope") {
            if scope == "pinned" { session.scope = .pinned }
            else if scope.hasPrefix("folder:") { session.scope = .folder(NotebookPath(String(scope.dropFirst(7)))) }
            else if scope.hasPrefix("tag:") { session.scope = .tag(String(scope.dropFirst(4))) }
            else { session.scope = .all }
        }
        if let note = defaults.string(forKey: "NmwOpenNote") { session.selection = NotebookPath(note) }
        if defaults.bool(forKey: "NmwReportProblem"), SupportDesk.isAvailable {
            try? await Task.sleep(for: .seconds(1.5))
            SupportDesk.report(from: session, notebooks: library.entries.count)
        }
    }
    #endif

    @ViewBuilder private var detail: some View {
        if session.scope == .trash {
            TrashDetail(session: session)
        } else if let path = session.selection {
            let model = session.editor(for: path)
            NoteEditorView(
                model: model,
                root: session.notebook.root,
                previews: session.previews,
                attachments: session.config.attachments,
                version: session.contentVersion,
                linkableNotes: { (try? session.index.notes(sortedBy: .title)) ?? [] },
                onLink: handle,
                onStoredFiles: { _ in },
                backlinks: { (try? session.index.backlinks(to: path)) ?? [] },
                onOpenNote: { session.selection = $0 },
                reading: $session.isReading,
                fullScreen: fullScreen,
                onController: { session.activeController = $0 }
            )
            // The model, not the path: a rename (e.g. after the heading) keeps the editor.
            .id(model.documentID)
            #if os(macOS)
            .navigationTitle(session.notes.first { $0.path == path }?.title ?? path.stem)
            #else
            // The note's own first line is its title; don't repeat it above the text.
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            #endif
        } else {
            // Just the background: the note list already says when there's nothing to pick.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { WelcomeBackground() }
        }
    }

    private func handle(_ action: LinkAction) {
        switch action {
        case .note(let path):
            if FileManager.default.fileExists(atPath: session.notebook.url(for: path).path) {
                session.selection = path
            } else {
                missingNote = path
            }
        case .standalone(let url): library.open(file: url)
        case .file(let url): openURL(url)
        case .external(let url): openURL(url)
        case .none: break
        }
    }
}

struct LinkFixBanner: View {
    let session: NotebookSession
    let fix: LinkFixSummary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
            Text(message).font(.callout)
            if !fix.notes.isEmpty || fix.move != nil { Button("Undo") { Task { await session.undoLinkFix() } } }
            Button { session.linkFix = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .task(id: fix.id) {
            try? await Task.sleep(for: .seconds(8))
            if session.linkFix?.id == fix.id { session.linkFix = nil }
        }
    }

    private var message: String {
        var parts: [String] = []
        if let move = fix.move {
            parts.append(move.from.parent == move.to.parent ? String(localized: "Renamed to “\(move.to.stem)”") : String(localized: "Moved to \(move.to.parent?.rawValue ?? session.name)"))
        }
        if !fix.notes.isEmpty {
            parts.append(fix.notes.count == 1 ? "updated links in 1 note" : "updated links in \(fix.notes.count) notes")
        }
        if !fix.skipped.isEmpty { parts.append("\(fix.skipped.count) changed meanwhile, left as is") }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct SidebarView: View {
    @Bindable var session: NotebookSession
    let library: Library
    let addNotebook: () -> Void
    @State private var renamingFolder: NotebookPath?
    @State private var folderName = ""
    @State private var errorMessage: String?
    @State private var trashingFolder: NotebookPath?
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.system
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone: going back clears the list's selection; the scope stays, and
    /// tapping the same row again pushes the note list again.
    @State private var compactSelection: NotebookSession.Scope?
    #endif

    private var selection: Binding<NotebookSession.Scope?> {
        #if os(iOS)
        if sizeClass == .compact {
            return Binding(get: { compactSelection }, set: { value in
                compactSelection = value
                if let value { session.scope = value }
            })
        }
        #endif
        return Binding(get: { session.scope }, set: { if let s = $0 { session.scope = s } })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                Label("All Notes", systemImage: "note.text").tag(NotebookSession.Scope.all)
                Label("Pinned", systemImage: "pin").tag(NotebookSession.Scope.pinned)
            }
            Section("Folders") {
                // The notebook's own folder is the parent of its subfolders.
                if session.folders.isEmpty {
                    rootRow(nil)
                } else {
                    #if os(iOS)
                    // A tap on a row opens the folder; only the chevron expands it
                    // (a DisclosureGroup on iOS gives the whole row to expanding).
                    let rootOpen = Binding(get: { !session.isRootCollapsed }, set: { session.isRootCollapsed = !$0 })
                    rootRow(AnyView(DisclosureChevron(isExpanded: rootOpen)))
                    if rootOpen.wrappedValue {
                        FolderRows(nodes: session.folders, session: session, row: folderRow, depth: 1)
                    }
                    #else
                    DisclosureGroup(isExpanded: Binding(get: { !session.isRootCollapsed }, set: { session.isRootCollapsed = !$0 })) {
                        FolderRows(nodes: session.folders, session: session, row: folderRow)
                    } label: {
                        rootRow(nil)
                    }
                    #endif
                }
            }
            if !session.tags.isEmpty {
                Section("Tags") {
                    ForEach(session.tags, id: \.tag) { tag in
                        HStack {
                            Label(tag.tag, systemImage: "number")
                            Spacer()
                            Text("\(tag.count)").foregroundStyle(.secondary).font(.caption)
                        }
                        .tag(NotebookSession.Scope.tag(tag.tag))
                    }
                }
            }
            if !session.trashItems.isEmpty || session.scope == .trash {
                Section {
                    Label("Recently Deleted", systemImage: "trash")
                        .badge(session.trashItems.count)
                        .tag(NotebookSession.Scope.trash)
                }
            }
        }
        #if os(macOS)
        .safeAreaInset(edge: .top) { NotebookMenu(session: session, library: library, addNotebook: addNotebook).padding(.horizontal, 10).padding(.vertical, 6) }
        #endif
        .overlay(alignment: .bottom) {
            if session.isIndexing { ProgressView("Indexing…").controlSize(.small).padding(8) }
        }
        .sidebarStyle(sidebarStyle)
        #if os(iOS)
        // The notebook menu sits in the navigation bar, not in a row of its own below an empty title.
        .navigationTitle("")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NotebookMenu(session: session, library: library, addNotebook: addNotebook)
                    .fixedSize()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { session.isShowingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
            }
        }
        .sheet(isPresented: $session.isShowingSettings) { MobileSettings(session: session) }
        #endif
        #if os(macOS)
        .onDeleteCommand {
            if case .folder(let folder?) = session.scope { trashingFolder = folder }
        }
        #endif
        .confirmationDialog("Move “\(trashingFolder?.name ?? "")” to Recently Deleted?", isPresented: Binding(get: { trashingFolder != nil }, set: { if !$0 { trashingFolder = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let folder = trashingFolder { run { try await session.moveFolderToTrash(folder) } }
            }
        } message: {
            Text("The folder and the notes in it go to Recently Deleted (.nmw/trash), where they’re kept for 30 days and can be restored.")
        }
        .namePrompt("Rename Folder", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } }),
                    text: $folderName, actionTitle: "Rename", message: "Links to notes inside it are updated.") {
            if let folder = renamingFolder {
                let name = folderName
                run { try await session.renameFolder(folder, to: name) }
            }
        }
        .namePrompt("New Folder", isPresented: Binding(get: { session.newFolderRequest != nil }, set: { if !$0 { session.newFolderRequest = nil } }),
                    text: $folderName, actionTitle: "Create") {
            if let request = session.newFolderRequest { createFolder(named: folderName, in: request.parent) }
        }
        .onChange(of: session.newFolderRequest?.id) { _, id in if id != nil { folderName = "" } }
        .alert("Couldn’t Complete", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func rootRow(_ accessory: AnyView?) -> some View {
        FolderLabel(name: session.name, depth: 0, accessory: accessory)
            .tag(NotebookSession.Scope.folder(nil))
            .contextMenu {
                Button("New Folder…", systemImage: "folder.badge.plus") { newFolder(in: nil) }
                #if os(macOS)
                ShowInFinderButton(url: session.notebook.root)
                #endif
            }
            .modifier(FolderDropTarget(session: session, folder: nil, onError: { errorMessage = $0 }))
    }

    private func folderRow(_ node: FolderNode, accessory: AnyView?, depth: Int) -> AnyView {
        AnyView(
            FolderLabel(name: node.name, depth: depth, accessory: accessory)
                .tag(NotebookSession.Scope.folder(node.path))
                .draggable(NotebookDragItem(notebook: session.notebook, paths: [node.path])) {
                    Label(node.name, systemImage: "folder").padding(6).background(.regularMaterial, in: Capsule())
                }
                .contextMenu {
                    Button("New Folder…", systemImage: "folder.badge.plus") { newFolder(in: node.path) }
                    Button("Rename…", systemImage: "pencil") { folderName = node.name; renamingFolder = node.path }
                    Menu("Move To", systemImage: "folder") {
                        Button(session.name, systemImage: "books.vertical") { move(node.path, to: nil) }
                            .disabled(!session.canMove(node.path, toFolder: nil))
                        ForEach(NoteListView.flatten(session.folders), id: \.path) { folder in
                            Button(folder.path.rawValue, systemImage: "folder") { move(node.path, to: folder.path) }
                                .disabled(!session.canMove(node.path, toFolder: folder.path))
                        }
                    }
                    #if os(macOS)
                    ShowInFinderButton(url: session.notebook.url(for: node.path))
                    #endif
                    Divider()
                    Button("Move to Trash…", systemImage: "trash", role: .destructive) { trashingFolder = node.path }
                }
                .modifier(FolderDropTarget(session: session, folder: node.path, onError: { errorMessage = $0 }))
        )
    }

    private func move(_ folder: NotebookPath, to target: NotebookPath?) {
        run { try await session.move([folder], toFolder: target) }
    }

    /// Asks for the name first: creating "New Folder" and renaming it raced the file watcher.
    private func newFolder(in parent: NotebookPath?) {
        session.newFolderRequest = .init(parent: parent)
    }

    private func createFolder(named name: String, in parent: NotebookPath?) {
        do {
            session.scope = .folder(try session.createFolder(named: name, in: parent))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await action() } catch { errorMessage = error.localizedDescription }
        }
    }
}

/// A sidebar folder that takes dragged notes and folders, highlighted while
/// something that can move there hovers over it.
struct FolderDropTarget: ViewModifier {
    let session: NotebookSession
    let folder: NotebookPath?
    let onError: (String) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: NotebookDragItem.self) { items, _ in
                let paths = items.flatMap { $0.items(in: session.notebook) }.filter { session.canMove($0, toFolder: folder) }
                guard !paths.isEmpty else { return false }
                Task { @MainActor in
                    do { try await session.move(paths, toFolder: folder) } catch { onError(error.localizedDescription) }
                }
                return true
            } isTargeted: { isTargeted = $0 }
            .background {
                if isTargeted { RoundedRectangle(cornerRadius: 6).fill(Palette.accentColor.opacity(0.25)).padding(-4) }
            }
    }
}

#if os(macOS)
/// Reveals a note or folder in Finder.
struct ShowInFinderButton: View {
    let url: URL

    var body: some View {
        Button("Show in Finder", systemImage: "finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
#endif

/// The folder tree: every level starts expanded, with its disclosure arrow visible.
struct FolderRows: View {
    let nodes: [FolderNode]
    let session: NotebookSession
    /// A folder's row, with its chevron (iOS) and nesting depth.
    let row: (FolderNode, AnyView?, Int) -> AnyView
    var depth = 0

    var body: some View {
        // A leaf that gains a subfolder becomes a DisclosureGroup; under the same
        // identity the Mac's outline left ghost rows behind, so the shape is part of it.
        ForEach(nodes, id: \.rowID) { node in
            if let children = node.children {
                #if os(iOS)
                let open = expanded(node.path)
                row(node, AnyView(DisclosureChevron(isExpanded: open)), depth)
                if open.wrappedValue {
                    AnyView(FolderRows(nodes: children, session: session, row: row, depth: depth + 1))
                }
                #else
                DisclosureGroup(isExpanded: expanded(node.path)) {
                    AnyView(FolderRows(nodes: children, session: session, row: row, depth: depth + 1))
                } label: {
                    row(node, nil, depth)
                }
                #endif
            } else {
                row(node, nil, depth)
            }
        }
    }

    private func expanded(_ path: NotebookPath) -> Binding<Bool> {
        Binding(
            get: { !session.collapsedFolders.contains(path) },
            set: { open in
                if open { session.collapsedFolders.remove(path) } else { session.collapsedFolders.insert(path) }
            }
        )
    }
}

private extension FolderNode {
    var rowID: String { children == nil ? path.rawValue : path.rawValue + "/" }
}

/// A folder's name and icon. On iOS, nested folders are indented by hand
/// (no DisclosureGroup there), and a folder with subfolders has its chevron.
struct FolderLabel: View {
    let name: String
    let depth: Int
    let accessory: AnyView?

    var body: some View {
        #if os(iOS)
        HStack(spacing: 0) {
            Label(name, systemImage: "folder")
                .padding(.leading, CGFloat(depth) * 18)
            Spacer(minLength: 0)
            if let accessory { accessory }
        }
        #else
        Label(name, systemImage: "folder")
        #endif
    }
}

#if os(iOS)
/// The expand / collapse control for a folder row, apart from the row's own tap.
struct DisclosureChevron: View {
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
        } label: {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // A 44 pt target that doesn't make the row taller than its neighbours.
        .padding(.vertical, -10)
        .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
    }
}
#endif

/// Switch notebooks, add one, or remove the current one from the library.
struct NotebookMenu: View {
    let session: NotebookSession
    let library: Library
    let addNotebook: () -> Void

    var body: some View {
        Menu {
            // An inline picker: each notebook with an icon, the current one checked.
            Picker("Notebook", selection: Binding(get: { library.selectedID ?? "" }, set: { library.selectedID = $0 })) {
                ForEach(library.entries) { entry in
                    Label(entry.name, systemImage: "book.closed").tag(entry.id)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Add Notebook…", systemImage: "plus", action: addNotebook)
            Button("Import from Obsidian…", systemImage: "square.and.arrow.down.on.square") { session.isShowingObsidianImport = true }
            #if os(macOS)
            // iPhone / iPad: ⇧⌘P with a keyboard only; without one the buttons are quicker.
            Button("Command Palette…", systemImage: "command") { session.isShowingPalette = true }
            #endif
            #if !os(macOS)
            Button("Settings…", systemImage: "gearshape") { session.isShowingSettings = true }
            #endif
            if SupportDesk.isAvailable {
                Button("Report a Problem…", systemImage: "exclamationmark.bubble") {
                    SupportDesk.report(from: session, notebooks: library.entries.count)
                }
            }
            if let current = library.entries.first(where: { $0.id == library.selectedID }) {
                // Only forgets the folder; its files stay where they are.
                Button("Remove “\(current.name)” from Notes my Way", systemImage: "minus.circle") { library.remove(current) }
            }
        } label: {
            // Not a Label: toolbars (iOS) would show only its icon.
            HStack(spacing: 6) {
                Image(systemName: "books.vertical")
                Text(session.name)
                #if os(iOS)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                #endif
            }
            .font(.headline)
            .padding(.horizontal, 4)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if os(iOS)
/// Settings on iPhone and iPad: app-wide ones and this notebook's.
struct MobileSettings: View {
    let session: NotebookSession
    @Environment(\.dismiss) private var dismiss
    #if DEBUG
    /// Screenshots: `-NmwSettingsPage general|appearance|themes`.
    @State private var path: [String] = UserDefaults.standard.string(forKey: "NmwSettingsPage").map { [$0] } ?? []
    #else
    @State private var path: [String] = []
    #endif

    var body: some View {
        NavigationStack(path: $path) {
            List {
                NavigationLink(value: "general") { Label("General", systemImage: "gearshape") }
                NavigationLink(value: "appearance") { Label("Appearance", systemImage: "paintpalette") }
                NavigationLink(value: "themes") { Label("Themes", systemImage: "swatchpalette") }
                NavigationLink { NotebookSettingsForm(session: session).navigationTitle(session.name) } label: {
                    Label("“\(session.name)” Notebook", systemImage: "books.vertical")
                }
                NavigationLink(value: "about") { Label("About", systemImage: "info.circle") }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: String.self) { page in
                switch page {
                case "appearance": AppearanceSettingsForm().navigationTitle("Appearance")
                case "themes": ThemesSettingsForm().navigationTitle("Themes")
                case "about": AboutView().navigationTitle("About")
                default: GeneralSettingsForm().navigationTitle("General")
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .themeInstallAlerts(inSettings: true)
    }
}
#endif

extension View {
    /// A list on the theme's page color (the note list), when the theme sets one.
    @ViewBuilder func themePage() -> some View {
        #if os(iOS)
        modifier(ThemedInsetPage())
        #else
        if let page = EditorAppearance.shared.pageColor {
            self
                .scrollContentBackground(.hidden)
                .background { page.ignoresSafeArea() }
        } else {
            self
        }
        #endif
    }

    #if os(iOS)
    /// iOS list cells paint their own background: the page color instead,
    /// and the accent for the selected row (iPad).
    @ViewBuilder func themeRow(selected: Bool) -> some View {
        if let page = EditorAppearance.shared.pageColor {
            listRowBackground(selected ? Palette.accentColor.opacity(0.22) : page)
        } else {
            self
        }
    }
    #endif

    /// "My Way": the icon's gradient behind the sidebar, with light text on it.
    @ViewBuilder func sidebarStyle(_ style: SidebarStyle) -> some View {
        switch style {
        case .system:
            #if os(iOS)
            // On iPhone and iPad the sidebar is a whole screen: the welcome watermark fills it.
            self
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        Color(uiColor: .systemGroupedBackground)
                        // A wash of the theme's page color.
                        EditorAppearance.shared.pageColor?.opacity(0.6)
                        WelcomeBackground()
                    }
                    .ignoresSafeArea()
                }
            #else
            // The theme's page color through the sidebar's glass.
            if let page = EditorAppearance.shared.pageColor {
                self
                    .scrollContentBackground(.hidden)
                    .background { page.opacity(0.55).ignoresSafeArea() }
            } else {
                self
            }
            #endif
        case .myWay:
            self
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        LinearGradient(colors: [Palette.sidebarTop, Palette.sidebarBottom], startPoint: .top, endPoint: .bottom)
                        #if os(iOS)
                        WelcomeBackground(tint: .white, glow: false)
                        #endif
                    }
                    .ignoresSafeArea()
                }
                .environment(\.colorScheme, .dark)
                .tint(.white)
        }
    }
}

#if os(iOS)
/// The note list as a rounded card on a background, like Notes. With a theme
/// the card is the page color and the background a shade darker (light and
/// dark alike: in dark mode Notes' cards are lighter than the page behind them).
private struct ThemedInsetPage: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let styled = content.listStyle(.insetGrouped)
        if let page = EditorAppearance.shared.pageColor {
            styled
                .scrollContentBackground(.hidden)
                .background {
                    page.overlay(Color.black.opacity(colorScheme == .dark ? 0.35 : 0.06)).ignoresSafeArea()
                }
        } else {
            styled
        }
    }
}
#endif
