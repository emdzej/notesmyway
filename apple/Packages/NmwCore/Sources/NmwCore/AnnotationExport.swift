//
//  AnnotationExport.swift
//  NmwCore
//
//  Highlights and side notes as a Markdown review (spec §3.6): each quote with its comment, in reading
//  order, grouped under the heading it sits below. For reviewing an article or a book.
//

import Foundation

public enum AnnotationExport {
    public struct Options: Sendable {
        /// Leave out highlights that have no comment.
        public var commentedOnly = false
        /// Add the highlight's color name before the quote.
        public var showColors = false
        /// After each entry add its raw anchor as an HTML comment (`<!-- nmw-anchor: {…} -->`): invisible when
        /// rendered, and a script can match the highlight back to the text with the quote and its context.
        public var includeAnchors = false
        public init(commentedOnly: Bool = false, showColors: Bool = false, includeAnchors: Bool = false) {
            self.commentedOnly = commentedOnly
            self.showColors = showColors
            self.includeAnchors = includeAnchors
        }
    }

    /// `colorNames` label the highlight colors when `showColors` is on (index = `Annotation.color`).
    public static func markdown(title: String, text: String, annotations: [Annotation],
                                options: Options = Options(), colorNames: [String] = []) -> String {
        var list = annotations
        let ranges = list.reanchor(in: text)
        let ns = text as NSString
        let headings = headingPositions(in: ns)

        let kept = list.filter { !options.commentedOnly || !$0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let placed = kept.compactMap { a in ranges[a.id].map { (a, $0) } }.sorted { $0.1.location < $1.1.location }
        let orphans = kept.filter { ranges[$0.id] == nil }

        var out = "# \(title)\n"
        var currentHeading: String?
        for (annotation, range) in placed {
            let heading = headings.last(where: { $0.location <= range.location })?.title
            if heading != currentHeading, let heading { out += "\n## \(heading)\n"; currentHeading = heading }
            out += entry(annotation, options: options, colorNames: colorNames)
        }
        if !orphans.isEmpty {
            out += "\n## Not found in the text\n"
            for annotation in orphans { out += entry(annotation, options: options, colorNames: colorNames) }
        }
        return out
    }

    private static func entry(_ a: Annotation, options: Options, colorNames: [String]) -> String {
        var quote = a.anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "\n> ")
        if options.showColors, colorNames.indices.contains(a.color) { quote = "**\(colorNames[a.color]):** " + quote }
        var s = "\n> \(quote)\n"
        let comment = a.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty { s += "\n\(comment)\n" }
        if options.includeAnchors { s += "\n<!-- nmw-anchor: \(anchorJSON(a)) -->\n" }
        return s
    }

    private struct RawAnchor: Encodable {
        let id: String
        let color: Int
        let quote: String
        let prefix: String
        let suffix: String
        let offset: Int
    }

    /// One line of JSON that can't end the comment early (`<` and `>` are escaped).
    private static func anchorJSON(_ a: Annotation) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let raw = RawAnchor(id: a.id, color: a.color, quote: a.anchor.quote, prefix: a.anchor.prefix,
                            suffix: a.anchor.suffix, offset: a.anchor.offset)
        let json = (try? encoder.encode(raw)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return json.replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e")
    }

    private static func headingPositions(in ns: NSString) -> [(location: Int, title: String)] {
        var result: [(Int, String)] = []
        var inFence = false
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { line, range, _, _ in
            guard let line else { return }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle() }
            guard !inFence, line.hasPrefix("#") else { return }
            let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            if line.dropFirst(line.prefix(while: { $0 == "#" }).count).first == " ", !title.isEmpty {
                result.append((range.location, title))
            }
        }
        return result
    }
}
