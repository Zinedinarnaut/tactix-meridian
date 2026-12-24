import Foundation

/// A single rendered message owns its parsed text. Repeated text in a table
/// shares inline spans, but other messages and citation lists never do.
struct PreparedMarkdown: Sendable {
    struct Input: Equatable, Sendable {
        let text: String
        let citations: [URL?]
        var research = false
    }

    let input: Input
    let blocks: [MarkdownBlock]
    let citedNumbers: [Int]
    let structured: AttributedString?
    private let spans: [String: AttributedString]

    func inline(_ text: String, citations: [URL?]) -> AttributedString? {
        guard citations == input.citations else { return nil }
        return spans[text]
    }

    /// Keep Foundation's Markdown parser off the main actor. The caller's
    /// view task is cancelled when its row is removed or its input changes.
    nonisolated static func prepare(_ input: Input, forDot: Bool = false, structured: Bool = false) async throws -> Self {
        try Task.checkCancellation()
        let blocks = MarkdownDocument(input.text).blocks
        var spans = [String: AttributedString]()
        var cited = [Int]()
        let links = forDot ? input.citations.map { DotBrowserPolicy.allowed($0) ? $0 : nil } : input.citations
        func add(_ text: String) throws {
            try Task.checkCancellation()
            guard spans[text] == nil else { return }
            let inline = MarkdownInline.attributed(text, citations: links)
            spans[text] = forDot ? DotInlineCitations.render(inline, links: links, research: input.research, cited: &cited) : inline
        }
        func visit(_ blocks: [MarkdownBlock]) throws {
            for block in blocks {
                switch block {
                case .paragraph(let text), .heading(_, let text):
                    try add(text)
                case .list(_, _, let items):
                    for item in items { try visit(item.blocks) }
                case .quote(let nested):
                    try visit(nested)
                case .table(let table):
                    try table.headers.forEach(add)
                    for row in table.rows { try row.forEach(add) }
                case .rule, .code:
                    break
                }
            }
        }
        // Textual receives only checked content. Retain the Atlas renderer
        // for citations, code actions, attachments and very large messages.
        var document: AttributedString?
        if structured && forDot && !input.research && input.citations.isEmpty,
           input.text.utf8.count <= 24_576, !input.text.contains("!["),
           !input.text.contains("```"), !input.text.contains("~~~"),
           let content = try? AttributedString(markdown: input.text),
           !content.runs.contains(where: { $0.imageURL != nil || $0.link != nil }) {
            document = content
        }
        try visit(blocks)
        try Task.checkCancellation()
        return Self(input: input, blocks: blocks, citedNumbers: cited, structured: document, spans: spans)
    }
}

/// Dot uses small tappable labels for receipt-backed references. The original
/// Markdown stays intact for copying, speech, notebook exports and future turns.
enum DotInlineCitations {
    enum Number: AttributedStringKey {
        typealias Value = Int
        static let name = "Atlas.DotCitationNumber"
    }
    private static let marker = try! NSRegularExpression(
        pattern: #"[\[【［]\h*[0-9]{1,3}(?:\h*[,，]\h*[0-9]{1,3}){0,7}\h*[\]】］]"#)

    static func render(_ source: AttributedString, links: [URL?], research: Bool, cited: inout [Int]) -> AttributedString {
        var text = source
        // Even ordinary Markdown links must be suitable for Dot's browser.
        // A search without usable results never falls back to model-supplied links.
        for run in source.runs {
            if let url = run.link, !DotBrowserPolicy.allowed(url) || (research && !links.contains(url)) {
                text[run.range].link = nil
            }
        }
        guard !links.isEmpty else { return text }
        let display = String(text.characters)
        let matches = marker.matches(in: display, range: NSRange(display.startIndex..., in: display))
        guard !matches.isEmpty else { return text }
        var output = AttributedString()
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range<AttributedString.Index>(match.range, in: text),
                  !text[range].runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }) else { continue }
            let numbers = text[range].characters.split { !$0.isNumber }.compactMap { Int(String($0)) }
            output.append(AttributedString(text[cursor..<range.lowerBound]))
            for number in numbers {
                // Keep an unavailable reference readable, without borrowing a
                // destination from another occurrence or renumbering later ones.
                output.append(AttributedString("\u{2005}"))
                guard number > 0, links.indices.contains(number - 1), let url = links[number - 1] else {
                    output.append(AttributedString("[\(number)]"))
                    continue
                }
                // Use a single glyph so the edge of a link can't wrap separately
                // from its number. Larger ordinals keep their full decimal label.
                let circled = "❶❷❸❹❺❻❼❽❾❿⓫⓬⓭⓮⓯⓰⓱⓲⓳⓴"
                let label = number <= circled.count
                    ? String(circled[circled.index(circled.startIndex, offsetBy: number - 1)])
                    : String(number)
                var badge = AttributedString(label)
                badge.link = url
                badge[Number.self] = number
                output.append(badge)
                if !cited.contains(number) { cited.append(number) }
            }
            cursor = range.upperBound
        }
        output.append(AttributedString(text[cursor...]))
        return output
    }
}
