# Status

Last updated 2026-10-29. See `spec.md` for the design.

## Done

- **Spec rewritten** for the native Apple + Go server architecture. The old web prototype is archived in `legacy/` (`legacy/spec-web.md`, `legacy/status-web.md`).
- **M0: engine multiplatform** (in the engine, now `../markdownkit`, branch `main`)
  - `b418c7f`: committed the pending Core/dynamic-wrapper split.
  - `7926d88`: parser, styler, renderer and both bridges compile for iOS (`Platform/Platform.swift` holds the aliases and shims; the AppKit view layer is behind `#if os(macOS)`).
  - `e3e63e0`: UIKit editor (`TextView/UIKit/`) and an iOS demo app (`Demo/iOS`, run `xcodegen` there).
  - `b14a578`: removed the screenshot-only `-tail` demo flag.
  - `07b635c`: removed wikilinks and wiki embeds (`[[…]]`, `![[…]]` render as plain text). Images use `ImageProvider` / `ImageRequest(source:)`, and `onLinkClick` gets every link destination.
- **M1: WYSIWYG tables** (spec §4.3)
  - `1514f59`: macOS grid (`TableGridView`), `MarkdownTable` model, `TableGridLayout`, "Edit as Markdown" reveal policy, undo/redo binding sync.
  - `01a1b3d`: shared key behaviour and context-menu commands (`TableGridNavigation`).
  - `6f45226`: iOS grid (`TableGridUIView`), growing cell editors, and two iOS fixes: programmatic edits no longer get smart dashes (a table's `---` was becoming `—`), and system fonts no longer resolve to Times after a restyle.
- **File drops**
  - `7b6f746`: `onDropFiles` hook on macOS and iOS. Dropped files go to the embedder, which stores them and returns the markdown to insert at the drop point (one undoable edit); `DroppedFile.markdownLink(to:)` builds image / file links.
- **Image and link attributes** (spec §3.5)
  - `a3f6bf3`: `{…}` after images and links parsed into `MarkdownAttributes` and hidden off-caret. Images honour `.icon` (inline), `.small` / `.medium` / `.large` / `.full`, `width=` / `height=`, `.left` / `.center` / `.right`, and the Obsidian `|200` alt hint. On macOS, image paragraphs restyle when the column width changes (iOS already rebuilt on width change). Links keep their attributes but render as plain links until preview cards land.
- **Link preview cards** (spec §4.4, engine side)
  - `4e8f165`: `LinkPreviewProvider` service and card rendering (`.small`, `.medium`, `.large`, `.full`, sized and aligned like images), source-above-card while the caret is on the link, inline `.icon`, an "unavailable" badge, loading fallback. Both platforms restyle when a provider's fingerprint changes (the UIKit wrapper ignored image fingerprint changes before).
  - Fix: link destinations without `://` (relative note paths, `mailto:`) reached `onLinkClick` as `https://…`; they now arrive as written, which note links in M3 depend on.
- **Rename:** "vault" is now "notebook" everywhere (spec, status, code). Obsidian vaults open as notebooks.
- **M2 (in progress): `apple/Packages/NmwCore`** (Swift 6, GRDB 7.11, macOS/iOS 26)
  - `Notebook` / `NotebookPath` (NFC, `..`-safe, notebook-relative), `NotebookScanner` (skips hidden files and folders), `Notebook.root(enclosing:)` (finds a `.nmw/` or `.obsidian/` folder above a file).
  - `NoteFile`: coordinated, atomic read/write for any URL (notebook or standalone); refuses to overwrite a file changed on disk (`changedOnDisk` carries the current text); keeps a UTF-8 BOM and line endings; rejects non-UTF-8 files.
  - `Frontmatter`: reads scalars and both list styles; edits one key in place (rest of the block and file untouched, CRLF kept), adds/removes the block as needed.
  - `NoteMetadata`: title (H1 / setext / file name), snippet, tags (frontmatter + inline, nested, not in code), links and images (nested, reference definitions, not in code spans), first image, pinned, created, search text.
  - `LinkTarget.resolve`: relative / `/`-rooted / percent-encoded paths, fragments, schemes, anchors; works the same for standalone files.
  - `NotebookIndex` (spec §6 schema) and `NotebookIndexer` actor: full `sync()` (re-reads only changed size/mtime), `update(paths)`, notes by folder and sort (pinned first), backlinks, tags with nesting, FTS search (prefix, diacritics-insensitive, all words, `tag:` / `path:` / `#tag`, FTS syntax inert).
  - Moves: `NotebookIndexer` reports `moved` (gone + new file with the same unique hash) from both `sync()` and `update()`; folder paths cover their contents. `NotebookIndex.linkEdits(for:)` + `LinkRewriter` compute the edits that keep links working (backlinks and the moved note's own links); nothing is written, the app applies them in M3.
  - `NotebookWatcher`: FSEvents on macOS, a folder `NSFilePresenter` on iOS, coalesced; `NotebookWatcher.changes(of:)` streams `IndexChanges`.
  - `AttachmentStore`: where the notebook settings say (default `.attachments/` next to the note; standalone files always next to them), names kept, " 2" / " 3" on clashes, identical files reused; returns the relative link path.
  - `LinkPreviewStore` + `HTMLMetadata`: synchronous lookups for the editor (`.loading` then a `version` bump), web pages from their meta tags (persisted in `link_previews`, images in a cache folder, 7-day refresh, networking switchable off), notes from the index or the file, other files via QuickLook thumbnails with kind and size.
  - `apple/project.yml`: xcodegen multiplatform app skeleton linking NmwCore and the engine, `.md` registered as a document type. Builds for macOS and iOS; UI is M3.
- **M3 (first cut): the app** (`apple/Packages/NmwUI`, app target in `apple/project.yml`)
  - `Library`: notebooks as security-scoped bookmarks, one `NotebookSession` each; routes opened `.md` files into their notebook or a standalone window.
  - `NotebookSession`: sync + watcher, scopes (All, Pinned, folder, tag) with search inside them, sort; new note (`Untitled.md`, `Untitled 2.md`), rename / move with automatic link fixing and a one-click undo banner, pin (frontmatter), move to `.nmw/trash/`. Open editors follow moves and reload outside edits.
  - `NoteEditorModel`: 500 ms autosave, outside edits adopted when nothing is unsaved, otherwise a conflict bar (Keep Mine / Use Disk Version / Keep Both, which saves a `(conflict …)` copy); non-UTF-8 files open read-only.
  - Editor wiring: images and preview cards resolve relative to the note, drops go to `AttachmentStore` (`![](…){.medium}` for images), link clicks open notes / files / URLs, "Link to Note…" (⌘L) fuzzy picker inserts `[Title](relative.md)`.
  - Views: three-column `NavigationSplitView` (notebook menu, All / Pinned, folder tree, tags with counts; note list with date, snippet, first-image thumbnail, context menu; editor), welcome screen, standalone-file windows (macOS) / sheet (iOS). Commands: New Note ⌘N, Link to Note ⌘L, Open File… ⇧⌘O, Add Notebook….
  - Added since: quick switcher (⌘O), inspector (⌥⌘I) with the outline (click jumps to the heading) and backlinks, folder context menu (New Folder, Rename… with link fixing, Move to Trash), "create it?" for links to missing notes, undo of nmw's own rename / move (the banner's Undo moves the file back and restores links), trash entries older than 30 days purged on open, standalone folder-access bar (sandbox; grant kept as a bookmark).
  - macOS app is sandboxed (user-selected files, app-scope bookmarks, network client) and ad-hoc signed for local runs.
  - Engine `38bc138`: `MarkdownEditorController.reveal(_:)`; `b746644`: macOS editor stays at the top when its viewport resizes (a bar appearing above it hid the first lines) and applies `safeAreaInsets` changes.
  - Engine `cd8ab36`: `MarkdownEditorController` (insert at the caret in one specific editor, `focus()`), and the UIKit wrapper takes `onDropFiles` before `onLinkClick` like AppKit.
- **Name and look:** the app is "Notes my Way" (abbreviation nmw everywhere: `NmwCore`, `NmwUI`, `.nmw/` notebook folder, settings keys), bundle ID `pl.emdzej.notesmyway`. App icon: cream page with a teal `#` on a teal-to-navy gradient (`design/icon-proposals/5-paper-hash-teal-a.png`, generated with fal `google/nano-banana-2.1`), rendered as an iOS full-bleed 1024 and a macOS rounded-square set. Accent `#0B6E8E` / `#3AB7CF` (dark) for controls and editor links.
- **Subfolders:** the notebook's folder is the parent row with its subfolders nested under it, expanded with visible arrows; selecting a folder lists only the notes directly in it (All Notes lists everything).
- **Notebook settings** (`.nmw/config.json`, Settings window ⌘, on macOS, "Notebook Settings…" sheet on iOS): attachment folder name (default `.attachments`), location (next to the note / notebook folder with a subfolder per note), show attachment folders in the sidebar (default off), web previews on/off. Unknown keys are preserved.
- **Tests**
  - Package (`swift test`, macOS): 144 pass, including end-to-end grid editing in a real window (cell edit, Tab, add row, Esc, undo/redo, context menu, Edit as Markdown, arrow into table).
  - NmwCore (`swift test` in `apple/Packages/NmwCore`): 60 pass (adds the outline and notebook config), on real temp folders (scan, sync, change detection, queries, file conflicts, BOM / CRLF, standalone files, link rewriting, rename and folder-move detection, FSEvents watcher end to end, attachments, HTML parsing, previews with a stubbed URLSession). Also builds for iOS.
  - NmwUI (`xcodebuild test -scheme NmwUI -destination 'platform=macOS'` in `apple/Packages/NmwUI`; `swift test` can't link the engine's dynamic product there): 19 pass (run from clean derived data; an incremental `build` then `test` can fail to link), covering folder create / rename / trash, missing-note creation, trash expiry, undo of a rename, and autosave, conflicts, own-save vs outside-change, rename + link fix + undo, moves through an open editor, pin, trash, an FSEvents edit reaching an open editor, drops, link classification, the picker's ranking.
  - Engine: 145 pass (the controller adds an AppKit insert-at-selection test).
  - Ran the real app: macOS (sandboxed) opened a standalone `.md` via `open -a`, with code highlighting; iOS simulator shows the welcome screen. A hosted snapshot of the three columns on a sample notebook looked right.
  - iOS (`xcodebuild test` on the `MarkdownEngineDemoiOS` scheme): 6 editor tests (grid + file drop) hosted by the demo app (package tests on iOS have no window scene).

- Look & settings (nmw 1024458, 1cf759e): lighter accent `#1A8FA8` / `#5CCFDB`; Settings › General: appearance (System / Light / Dark via NSApp.appearance), sidebar style (System Default / My Way gradient), notes open as Formatted / Markdown Source. Delete key trashes the selected note (selects the next) or folder (asks first); iOS swipe to trash / pin. Note list takes focus on click (selection stayed gray after editing).
- Editor (engine d7f389d…3ccfdc6, 186 tests): links use the theme color on macOS; markdown source mode (`configuration.renderingMode`, toolbar </> ⇧⌘M) with syntax colors; frontmatter parsed as a block and shown as chips (pin, #tags, key: value) until the caret enters; tables: hover "+" markers, row / column handle menus (insert, move, align, delete, fit), drag column borders → `{cols="30%,auto,120"}` line after the table; image / link marker menus (Size, Align, Preview Card), floating marker bar, Format menu using `MarkdownEditorController.setImageSize / setAlignment / setLinkPreview`.
- Shipped to a device as a Release build (development signing).

- Share / Print / PDF (branch `print`):
  - The engine's `MarkdownHTML` renders the note, and `NoteExport` styles and paginates it.
  - iOS: a Share button and a "…" menu (Find, Find and Replace, source toggle, outline) in the note toolbar; Print is in the share sheet, and ⌘P works on iPad keyboards.
  - macOS: a Share toolbar button (the sharing picker), plus File › Print… ⌘P, Export as PDF… and Share….
  - Also: Share… in the note list context menu, and Share / Print / Export as PDF in the command palette.
  - Tests: engine HTML 11; NmwUI export 3, including real PDFs of demo notes.

- **Import from Obsidian** (macOS and iOS: notebook menu, File menu on the Mac, palette)
  - NmwCore `ObsidianImporter`: `scan` lists the vault (hidden folders skipped: `.obsidian`, `.trash`) with its size; `run` copies notes to the same relative paths and keeps file dates. Resolution as in Obsidian: relative to the note, from the vault root, then by name anywhere (partial paths match as suffixes; the nearest match wins; case-insensitive). `[[Note|Alias]]`, `[[Note#Heading]]` (GitHub-style slug), `[[#Heading]]`, `![[img|300x200]]` → `{width=300 height=200}`, file embeds → links, note embeds → links (counted), `#^block` fragments dropped, `[[Note\|Alias]]` in tables. Standard Markdown links to vault files are re-pointed. Linked files go through `AttachmentStore` (identical copies reused); unlinked files are copied in place. Unresolved links stay as written (counted). Frontmatter, fenced code and code spans untouched.
  - `ObsidianImportView` (both platforms, `fileImporter`); refuses a folder that contains the current notebook. Shared `ImportSize` (estimate formatting, free-space warning, unique folder name).
  - Tests: 4 in NmwCore on a synthetic vault. **Not tried by hand** in the app, nor on a real vault.

- **Import from Apple Notes** (macOS, File › Import from Apple Notes…, also in the palette)
  - NmwCore `AppleNotes/`: `ProtoReader` (minimal protobuf), `Gzip`, `AppleNoteBody` (note_text plus attribute runs; field numbers from the community `notestore.proto`), `AppleNoteMarkdown`, `AppleNotesLibrary` (copies NoteStore.sqlite with its WAL to /tmp and reads it with GRDB; columns are looked up since their suffixes vary by macOS version), and `AppleNotesImporter`.
  - Writes one `.md` per note, in folders mirroring Notes' folders (account folders only with more than one account). `created` and `pinned` go in frontmatter, and the file dates are set. Attachments go through `AttachmentStore`: media files, and the fallback images of drawings and scans. `#tags` and inline note links (resolved to the imported file) are kept. Locked notes, Recently Deleted and deleted notes are skipped.
  - Tables (`com.apple.notes.table`): `AppleNoteTable` decodes the gzipped CRDT document in `ZMERGEABLEDATA1`. It finds the `com.apple.notes.ICTable` map, orders rows and columns from the `crRows` / `crColumns` ordered sets (UUID positions, with the contents dictionary's aliases), and reads cells from `cellColumns` (column → row → Note). The result is a GFM table with the first row as header; cell formatting is kept, `|` is escaped and line breaks become `<br>`. A table that doesn't decode leaves a visible line and is counted in the report.
  - Tests: 10 in NmwCore on synthetic data (bodies and tables encoded like Notes, a NoteStore.sqlite with the same tables).
  - The sheet shows an estimate (`AppleNotesImporter.estimatedSize()`: importable notes' compressed bodies plus their attachment files, by `ZNOTE`; gallery pages skipped) and warns when the notebook's volume has less free space.
  - **Not yet run on a real Notes library.** The schema and protobuf fields follow community documentation; expect column or style fixes on first contact.

- **Engine is MarkdownKit** (`emdzej/markdownkit`, `../markdownkit`), its own project derived from nodes-app/swift-markdown-engine (README "Origins", NOTICE). Upstream fixes ported selectively:
  - `f470581`, `ba83618`: crash fixes for stale code-block ranges after a document swap (#151, #162).
  - `818de43` (#107, partial): styled text built off-screen and applied at once; indexed wide restyles; no second styling pass on rebuild; cached regexes and widths; on-disk SwiftMath cache (with an iOS version). A 340k-character note opens in ~1.6 s instead of ~2.3 s. Includes a fix for upstream's caret jump on unchanged rebuilds.
  - `38dfd72` (#140): inline parsing linear in spans per region.
  - `eab1f1b` (#149): list restyles scoped to the affected items (one line in a 2,000-item list: 78 ms → 0.6 ms).
  - `38ac6c3` (#96, partial): the parse cache is invalidated from text-storage edits; restyles scoped for formulas, tables, images and frontmatter. A keystroke in a 340k note takes 77 ms instead of 233 ms; a note with 60 tables takes 2.7 ms instead of 54 ms. Applied on iOS too.
  - Follow-ups: off-screen rebuild on iOS, the iOS selection handler's full marker scan, a table image cache, passing parsed blocks to the styler. Not typed through by hand on iOS yet.
- **Open-source prep:** GPLv3 `LICENSE`, `CONTRIBUTING.md`, `CLA.md`, `THIRD-PARTY-NOTICES.md`; Settings › About with every licence's full text (NmwUI resources, tested); device details moved to the git-ignored `AGENTS.local.md`. Version 0.1.0 (1) for all targets; `apple/scripts/release-mac.sh` builds the Developer ID-signed, notarised DMG.

## Not yet verified

- Typing with a real software keyboard on device; the keyboard-keeper hand-off between cells is only exercised in tests.
- iOS editor basics outside tables: caret-driven marker reveal, list continuation on Enter, checkbox taps, link taps, IME/marked text.
- Wide tables (horizontal scroll) with an active cell editor, on both platforms.
- File drops from real drag sessions: tests call the insertion directly. Finder / Files / Photos drags should be tried by hand.
- Image attributes and preview cards on iOS: shared styler code, covered by macOS tests; the iOS editor tests still pass but don't exercise cards. Layout was checked in macOS snapshots only (light mode; dark mode not looked at).
- Clicking a card: relies on the card's anchor character keeping the link attribute; covered by reasoning, not by a click test.
- NmwCore on large notebooks (thousands of notes): `sync()` reads changed files serially; no timing yet.
- The iOS watcher (folder file presenter) compiles but isn't exercised by tests; presenters only hear about coordinated writes.
- Move detection needs both halves of a rename in one event batch; FSEvents delivers them together in testing, but a slow or split delivery would show as remove + add (no link rewrite).
- QuickLook thumbnails in previews: the test only covers a file whose thumbnail may fail (an empty PDF); real thumbnails aren't checked.
- NmwCore inside the app sandbox and with iCloud placeholders (not-downloaded files fail to read and land in `failed`); both are untested until M3 / M5.
- File promises (images dragged out of Safari or Photos on macOS arrive as promises, not file URLs) are not handled yet.

## Known gaps (UIKit editor)

- Size menu for images and cards (context menu / pinch) is not built yet (M4).
- Not ported from AppKit yet: code-block copy button, find, Writing Tools hooks, placeholder, scroll-away header, reading column.
- Code-block background selection cut-out depends on `textLayoutManager.textSelections`, which UITextView may not keep in sync.
- On macOS, the input handlers edit via `shouldChangeText` + `replaceCharacters` + `didChangeText` instead of `insertText(_:replacementRange:)`. Both are undoable, but LaTeX block auto-wrap deserves a manual check.

- Roadmap 4 (branch `app-features`): command palette (⇧⌘P, notebook menu on iOS) over commands and notes; Recently Deleted in the sidebar (restore to the original path or "Name 2", delete now, empty, read-only preview; `.nmw/trash/.index.json` keeps exact original paths); Move to Notebook… (note + its attachment-folder files, links to those rewritten; warns with the backlink count); notebook setting "Rename files to match the first heading" (`renameFilesToTitle`, debounced 1.5 s or on leaving the note, undo remembered per heading). The editor view is keyed by the model's `documentID`, so a rename keeps caret and keyboard. Tests: NmwCore 71, NmwUI 34.
## System integration (branch system-integration)

- Spotlight, `notesmyway://` links, App Intents (Create / Append / Open / Search / Get Text), widgets (Pinned / Recent, iOS Lock Screen), share extension (new note or Inbox.md) through the App Group; spec §5.1. Package `NmwShared` (3 tests); NmwUI `Integration/` (5 tests).
- Signing: App Groups need an Apple ID in Xcode › Settings › Accounts so `-allowProvisioningUpdates` can register the group and the extension App IDs. Until then iPhone builds pass `NMW_APP_GROUPS=NO` (signed with the wildcard profile; widgets and share can't see the app's data then). macOS uses the team-prefixed group with ad-hoc signing.
- Not verified on a device or in a running app: Spotlight results, widget rendering, the share sheet, Siri phrases.

## Not yet verified (2026-10-29 batch)

- Table markers / drag resize, marker bar, source-mode switch and frontmatter chips were tested by unit tests and hosted snapshots, not clicked through in the running app (screen was locked). iOS paths compiled only.
- Table rows: no per-row heights (by design); the cell editor is single-line for wrapped cells; GitHub may render the `{cols=…}` line as a table row.

## Paste images, `[[` links, word count

- **Paste images** (macOS and iOS): `EditorSetup.pasteHandler` stores pasted images through `AttachmentStore` and inserts `![](…){.medium}` on its own line, one undo step. macOS: image files copied in Finder keep their names; image data (screenshots, Preview, Safari's Copy Image) becomes `Pasted image yyyy-MM-dd at HH.mm.png` (`AttachmentStore.pastedImageName`, `store(_ data:)`; same bytes reuse the file, others get " 2"). Text that comes with a picture of itself (Numbers / Excel cells, Pages) still pastes as text. iOS keeps the pasteboard's encoding (GIF, HEIC, JPEG, PNG, WebP). Engine: UIKit `onPasteImage: (UIPasteboard) -> String?` (`MarkdownUITextView+Paste.swift`: `paste(_:)`, and `canPerformAction` offers Paste for images); both platforms put the image on its own line (`BlockInsertion`) through `insertMarkdown`.
- **`[[` links:** typing `[[` (outside code and frontmatter; not `[[[`, `![[`, `\[[`) opens the note picker as a popover at the caret (a sheet on iPhone). Picking replaces `[[` and the auto-closed `]]` with `[Title](relative.md)`, exactly what ⌘L writes (`NoteLinkCompletion` in NmwCore); Esc or `]]` typed in the picker leaves the text as typed. Engine: `MarkdownEditorController.replace(_:with:actionName:)` and `caretRect`.
- **Word count:** `TextStatistics` (NmwCore) counts words and characters without frontmatter, fence lines, markers or link destinations; the inspector's footer shows the note's and, with a selection, the selection's (engine: observable `MarkdownEditorController.selection`).
- Tests: NmwCore 94 (adds statistics, link completion, pasted-image naming and storing data); NmwUI 54 (adds the macOS paste hook on private pasteboards: image data, Safari-style image + URL, text with a picture, Finder image vs. other files); engine 299 (adds `BlockInsertion` and an AppKit `replace` / `caretRect` / `selection` test). Built for macOS and the iOS simulator.
- **Not tried by hand:** real pastes (Finder, Preview, Safari, iOS Photos; sandbox access to pasted Finder URLs), the popover's position and focus on macOS, iPad and iPhone, Esc in the popover, and the iOS Paste menu item appearing for images.

## Zoom

- **macOS:** View › Actual Size (⌘0), Zoom In (⌘+, and plain ⌘= through a key monitor in `NmwAppDelegate`), Zoom Out (⌘−). iPhone and iPad: Smaller Text / size / Larger Text in the editor's "…" menu (tapping the size resets it). All step `EditorAppearance.fontSize` by 1 pt within 11–28 pt, so zoom is the Settings text size: app-wide and remembered.
- Built for macOS and installed on the iPhone. **Not tried by hand:** the shortcuts, and whether the "…" menu stays open between taps and updates the size label.

## Polish

- The apps (app, widgets, share extension, Siri phrases, document type names) are in English and Polish: `apple/Localization/*.xcstrings` (≈410 strings, plurals for counts in both languages). `scripts/sync-strings.sh` merges the strings both platforms' builds extract and lists any without Polish. Plain `String` UI text moved to `String(localized:)`; `namePrompt`, `NotePicker` and the format-bar helpers take `LocalizedStringKey`.
- Settings › General › Language: System / English / Polski (`AppLanguage`, the app's `AppleLanguages`; the Mac offers Restart, iOS asks to reopen). Widgets and the share extension follow the system language.
- Engine (MarkdownKit): menu titles, table handle menus, marker bar and undo names through `EngineStrings.localized` with its own catalog; the context menu finds the system Font submenu by its Show Fonts item, not its English title.
- Checked in a running Mac test copy launched in Polish (sidebar, list, title, dates). **Not tried by hand:** the Language picker and Restart, iOS screens, widgets, share sheet, Siri phrases, Finder's document kinds.

## Report a Problem (ALIAS)

- Help › Report a Problem… (Mac), the notebook menu and the palette: ALIAS's report sheet (`AliasSupport` / `AliasSupportUI` 0.4.1) to the desk at help.getalias.support, product `notesmyway` (`apple/Support/alias-product.json`), keys `ios-1` and `macos-1` in the git-ignored `apple/App/Secrets.xcconfig` (no file: no menu item). `Integration/SupportDesk.swift`, `Views/ReportProblemView.swift`; the sheet's words come from the app's catalog (Polish too).
- Context: screen kind, note and notebook counts (removable), editor mode, platform, app language; never titles, text or paths. The window's screenshot is taken when the sheet opens but added only by Add Screenshot; email addresses in the report text are masked (a product redaction rule).
- Identity: the Keychain on iOS; on the Mac the data protection keychain when the build is entitled for it, else a 0600 file in the sandbox (an ad hoc build gets `KeychainError` from the keychain).
- Checked in a running Mac test copy: a report with a screenshot reached the desk with its context, support's answer showed in Your Reports. **Not tried:** iOS, Polish, the screenshot editor, a Developer ID build's keychain.

## Known gaps (app)

- Not built yet: "Move to Notebook…" for standalone files, drag-to-move in the sidebar. Palette, Recently Deleted, Move to Notebook… and the heading rename are unit-tested and built for macOS and iOS but not clicked through in the running app.
- An image that can't be loaded shows as its file name (markers hidden) rather than as dimmed markdown; engine behaviour.
- Verified in the running sandboxed macOS app: the folder-access bar appears for a standalone note whose folder isn't granted, and the text starts below it. Not clicked through: the Allow panel itself.
- Not tried by hand: picking a folder, typing and autosave in the running app, drag and drop, renames from the context menu, preview cards fetching real pages, iPad layout, iOS notebook flow (only the welcome screen was looked at).

## Next

1. Try the app by hand on macOS and iPad (list above), fix what turns up.
2. M4 polish (size menu for images and cards), then M5 iCloud.

- Highlights and side notes (spec §3.6): sidecar store, anchors, editor drawing, margin cards, popover, inspector list, export, follow renames/moves/trash. Mac verified offscreen; iPhone/iPad built but untested on device; no selection-menu entry yet.
- Reading mode (hides sidebar and list; Mac/iPad, ⌃⌘R) and opt-in "reopen where you left off" per note (spec §5.x). Engine: topVisibleCharacter / scroll(toCharacter:) / onScroll, tested headless; not yet tried by hand. Polish strings for highlights and these added.
- Mermaid diagrams: ```` ```mermaid ```` blocks drawn as pictures (mermaid.js 12.4.1 bundled, hidden web view, snapshot to image; engine `DiagramRenderer` service + `styleDiagrams` pass). Tried on the iPad simulator (flowcharts, sequence, a broken one stays code, light and dark); not yet on the Mac or by hand. Wide diagrams are scaled down to the page and get small; a tap-to-zoom viewer and export are still to do.
- iPad full screen: arrows at the note's top left toggle only-the-note / all three columns (the system sidebar button only adds columns, so there was no way back to the launch view). Reading mode restores the columns it hid. Spec §5.x. Polish strings added.
- Two kinds: `==highlight==` in the Markdown (engine: parsed, styled, `<mark>` in HTML, ⇧⌘H) and side notes in the sidecar (blue, ⌥⌘H, selection menu "Add Side Note"); the color choice is gone.
