import Foundation
import Testing
@testable import NmwCore

@Suite("Annotations")
struct AnnotationTests {
    private func range(of s: String, in text: String, nth: Int = 0) -> NSRange {
        var r = NSRange(location: 0, length: 0)
        var from = 0
        for _ in 0...nth {
            r = (text as NSString).range(of: s, range: NSRange(location: from, length: (text as NSString).length - from))
            from = r.location + 1
        }
        return r
    }

    @Test func anchorResolvesWhereItWas() throws {
        let text = "# Title\n\nThe quick brown fox jumps over the lazy dog."
        let r = range(of: "brown fox", in: text)
        let anchor = try #require(TextAnchor(range: r, in: text))
        #expect(anchor.resolve(in: text) == r)
    }

    @Test func anchorFollowsTextInsertedAbove() throws {
        let text = "Intro.\n\nThe quick brown fox jumps."
        let anchor = try #require(TextAnchor(range: range(of: "brown fox", in: text), in: text))
        let edited = "A new paragraph before it, with 😀 emoji.\n\n" + text
        let found = try #require(anchor.resolve(in: edited))
        #expect((edited as NSString).substring(with: found) == "brown fox")
    }

    @Test func repeatedQuotePicksTheOneWithMatchingContext() throws {
        let text = "alpha cat omega. beta cat gamma. delta cat sigma."
        let second = range(of: "cat", in: text, nth: 1)
        let anchor = try #require(TextAnchor(range: second, in: text))
        let edited = "Extra line.\n" + text
        let found = try #require(anchor.resolve(in: edited))
        let ns = edited as NSString
        #expect(ns.substring(with: NSRange(location: found.location - 5, length: 8)) == "beta cat")
    }

    @Test func deletedTextOrphansTheAnchor() throws {
        let text = "Keep this. Remove this part. Keep that."
        let anchor = try #require(TextAnchor(range: range(of: "Remove this part", in: text), in: text))
        #expect(anchor.resolve(in: "Keep this. Keep that.") == nil)
    }

    @Test func reanchorMovesOffsetsAlong() throws {
        let text = "one two three"
        var list = [Annotation(anchor: try #require(TextAnchor(range: range(of: "two", in: text), in: text)))]
        let edited = ">>> " + text
        let ranges = list.reanchor(in: edited)
        #expect(ranges[list[0].id] == range(of: "two", in: edited))
        #expect(list[0].anchor.offset == range(of: "two", in: edited).location)
    }

    @Test func storeRoundTripsAndFollowsMoves() throws {
        let folder = try TempFolder()
        defer { folder.delete() }
        try folder.write("Projects/Idea.md", "Some text here")
        let notebook = Notebook(root: folder.url)
        let store = AnnotationStore(notebook: notebook)
        let note = try #require(NotebookPath("Projects/Idea.md"))
        let anchor = try #require(TextAnchor(range: NSRange(location: 5, length: 4), in: "Some text here"))
        try store.save([Annotation(color: 2, comment: "hello", anchor: anchor)], for: note)

        let loaded = store.load(note)
        #expect(loaded.count == 1 && loaded[0].comment == "hello" && loaded[0].color == 2)

        let moved = try #require(NotebookPath("Archive/Idea.md"))
        store.move(from: note, to: moved)
        #expect(store.load(note).isEmpty)
        #expect(store.load(moved).first?.comment == "hello")
        #expect(!FileManager.default.fileExists(atPath: store.folder.appending(path: "Projects").path))

        try store.save([], for: moved)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? []).isEmpty)
    }

    @Test func movingAFolderMovesItsAnnotations() throws {
        let folder = try TempFolder()
        defer { folder.delete() }
        let store = AnnotationStore(notebook: Notebook(root: folder.url))
        let note = try #require(NotebookPath("A/B/n.md"))
        let anchor = try #require(TextAnchor(range: NSRange(location: 0, length: 3), in: "abc def"))
        try store.save([Annotation(anchor: anchor)], for: note)
        store.move(from: try #require(NotebookPath("A")), to: try #require(NotebookPath("Z")))
        #expect(store.load(try #require(NotebookPath("Z/B/n.md"))).count == 1)
    }
}

@Suite("Annotations and the trash")
struct AnnotationTrashTests {
    @Test func trashedNotesTakeTheirAnnotationsAndRestoreThem() throws {
        let folder = try TempFolder()
        defer { folder.delete() }
        let store = AnnotationStore(notebook: Notebook(root: folder.url))
        let note = try #require(NotebookPath("Docs/n.md"))
        let anchor = try #require(TextAnchor(range: NSRange(location: 0, length: 3), in: "abc def"))
        try store.save([Annotation(comment: "kept", anchor: anchor)], for: note)

        store.trash(note, as: "1700000000 Docs - n.md")
        #expect(store.load(note).isEmpty)

        let back = try #require(NotebookPath("Docs/n 2.md"))
        store.restore(trashName: "1700000000 Docs - n.md", to: back)
        #expect(store.load(back).first?.comment == "kept")

        store.trash(back, as: "x")
        store.pruneStash(keeping: [])
        store.restore(trashName: "x", to: back)
        #expect(store.load(back).isEmpty)
    }

    @Test func foldersAndCrossNotebookTransfers() throws {
        let a = try TempFolder(), b = try TempFolder()
        defer { a.delete(); b.delete() }
        let sa = AnnotationStore(notebook: Notebook(root: a.url)), sb = AnnotationStore(notebook: Notebook(root: b.url))
        let note = try #require(NotebookPath("F/n.md"))
        let anchor = try #require(TextAnchor(range: NSRange(location: 0, length: 3), in: "abc def"))
        try sa.save([Annotation(anchor: anchor)], for: note)
        sa.trash(try #require(NotebookPath("F")), as: "t1")
        sa.restore(trashName: "t1", to: try #require(NotebookPath("G")))
        #expect(sa.load(try #require(NotebookPath("G/n.md"))).count == 1)

        sa.transfer(try #require(NotebookPath("G/n.md")), to: sb, as: try #require(NotebookPath("n.md")))
        #expect(sa.load(try #require(NotebookPath("G/n.md"))).isEmpty)
        #expect(sb.load(try #require(NotebookPath("n.md"))).count == 1)
    }
}

@Suite("Annotation export")
struct AnnotationExportTests {
    @Test func reviewIsInReadingOrderUnderHeadings() throws {
        let text = "# Book\n\n## Chapter 1\n\nAlpha beta gamma.\n\n## Chapter 2\n\nDelta epsilon."
        func note(_ q: String, _ c: String) throws -> Annotation {
            let r = (text as NSString).range(of: q)
            return Annotation(comment: c, anchor: try #require(TextAnchor(range: r, in: text)))
        }
        let list = [try note("epsilon", "second"), try note("beta", "first"), try note("Delta", "")]
        let md = AnnotationExport.markdown(title: "Review", text: text, annotations: list)
        #expect(md == "# Review\n\n## Chapter 1\n\n> beta\n\nfirst\n\n## Chapter 2\n\n> Delta\n\n> epsilon\n\nsecond\n")
        let only = AnnotationExport.markdown(title: "Review", text: text, annotations: list, options: .init(commentedOnly: true))
        #expect(!only.contains("Delta"))
    }

    @Test func orphansAreListedAtTheEnd() throws {
        let text = "Some text"
        let gone = Annotation(comment: "lost", anchor: TextAnchor(quote: "vanished", prefix: "", suffix: "", offset: 0))
        let md = AnnotationExport.markdown(title: "T", text: text, annotations: [gone])
        #expect(md.contains("## Not found in the text") && md.contains("> vanished") && md.contains("lost"))
    }

    @Test func rawAnchorsAreParseableAndCommentSafe() throws {
        let text = "Intro --> and <b>bold</b> text"
        let r = (text as NSString).range(of: "--> and <b>")
        let a = Annotation(id: "x1", comment: "c", anchor: try #require(TextAnchor(range: r, in: text)))
        let md = AnnotationExport.markdown(title: "T", text: text, annotations: [a], options: .init(includeAnchors: true))
        let line = try #require(md.split(separator: "\n").first { $0.hasPrefix("<!-- nmw-anchor: ") })
        #expect(line.hasSuffix(" -->") && line.dropLast(4).components(separatedBy: "-->").count == 1)
        let json = line.dropFirst("<!-- nmw-anchor: ".count).dropLast(4)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(obj["quote"] as? String == "--> and <b>" && obj["id"] as? String == "x1" && obj["offset"] as? Int == r.location)
        #expect(!AnnotationExport.markdown(title: "T", text: text, annotations: [a]).contains("nmw-anchor"))
    }
}
