import Foundation
import Testing
@testable import Atlas

@Suite("Assistant Markdown")
struct MarkdownTests {
    @Test("Headings, soft/hard line breaks, rules and Unicode stay separate blocks")
    func paragraphsAndHeadings() {
        let document = MarkdownDocument("# Hello **world**\r\n\r\nA café\ncontinues  \nnew line\n\n---\n\nSubtitle\n===\n\n### Small ###")
        #expect(document.blocks == [
            .heading(level: 1, text: "Hello **world**"),
            .paragraph("A café continues\nnew line"), .rule,
            .heading(level: 1, text: "Subtitle"), .heading(level: 3, text: "Small")
        ])
    }

    @Test("Code fences preserve code and close only with the matching marker and length")
    func longFences() {
        let document = MarkdownDocument("````swift title\nlet ticks = \"```\"\n```\n~~~\n# not a heading\n````\n\nAfter")
        #expect(document.blocks == [
            .code(language: "swift", text: "let ticks = \"```\"\n```\n~~~\n# not a heading", isClosed: true),
            .paragraph("After")
        ])
        #expect(MarkdownDocument("~~~python\r\n\tprint(1)\r\n\r\n~~~").blocks == [
            .code(language: "python", text: "\tprint(1)\n", isClosed: true)
        ])
    }

    @Test("Streaming partial fences remain readable code until the close arrives")
    func partialStreamingFence() {
        #expect(MarkdownDocument("```swi").blocks == [.code(language: "swi", text: "", isClosed: false)])
        #expect(MarkdownDocument("```swift\nlet value = 1\n``").blocks == [
            .code(language: "swift", text: "let value = 1\n``", isClosed: false)
        ])
        #expect(MarkdownDocument("```swift\nlet value = 1\n```").blocks == [
            .code(language: "swift", text: "let value = 1", isClosed: true)
        ])
        #expect(MarkdownDocument("```\nx\n``` trailing").blocks == [
            .code(language: nil, text: "x\n``` trailing", isClosed: false)
        ])
    }

    @Test("Task lists retain completion, nested lists and paragraphs after a list")
    func nestedTaskLists() {
        let document = MarkdownDocument("- [x] First **done**\n  - Child\n- [ ] Second\n\nAfter")
        #expect(document.blocks == [
            .list(ordered: false, start: 1, items: [
                MarkdownListItem(checked: true, blocks: [.paragraph("First **done**"),
                    .list(ordered: false, start: 1, items: [MarkdownListItem(checked: nil, blocks: [.paragraph("Child")])])]),
                MarkdownListItem(checked: false, blocks: [.paragraph("Second")])
            ]), .paragraph("After")
        ])
        #expect(MarkdownDocument("- [X]\n- [ ]").blocks == [
            .list(ordered: false, start: 1, items: [MarkdownListItem(checked: true, blocks: []), MarkdownListItem(checked: false, blocks: [])])
        ])
    }

    @Test("Ordered lists preserve their starting number and separate changed marker styles")
    func orderedLists() {
        #expect(MarkdownDocument("3) Third\n4) Fourth\n\n- Separate").blocks == [
            .list(ordered: true, start: 3, items: [MarkdownListItem(checked: nil, blocks: [.paragraph("Third")]), MarkdownListItem(checked: nil, blocks: [.paragraph("Fourth")])]),
            .list(ordered: false, start: 1, items: [MarkdownListItem(checked: nil, blocks: [.paragraph("Separate")])])
        ])
        #expect(MarkdownDocument("Version 1.2 is text").blocks == [.paragraph("Version 1.2 is text")])
    }

    @Test("Quotes retain blank separators, lists and nested quotes")
    func quotes() {
        #expect(MarkdownDocument("> Note\n>\n> - item\n>   > deeper").blocks == [
            .quote([.paragraph("Note"), .list(ordered: false, start: 1, items: [
                MarkdownListItem(checked: nil, blocks: [.paragraph("item"), .quote([.paragraph("deeper")])])
            ])])
        ])
    }

    @Test("Tables honor alignment, escaped and code-span pipes, and uneven row lengths")
    func tables() {
        let document = MarkdownDocument("| Feature | Inline | Value |\n| :--- | :---: | ---: |\n| A \\| B | `x|y` | 12 |\n| Short | value |\n| Extra | value | 3 | ignored |\n\nNext")
        #expect(document.blocks == [
            .table(MarkdownTable(headers: ["Feature", "Inline", "Value"], alignments: [.leading, .center, .trailing], rows: [
                ["A \\| B", "`x|y`", "12"], ["Short", "value", ""], ["Extra", "value", "3"]
            ])), .paragraph("Next")
        ])
        #expect(document.plainText.contains("A | B\tx|y\t12"))
    }

    @Test("Pipes without a valid delimiter row remain normal text")
    func malformedTables() {
        #expect(MarkdownDocument("a | b\nc | d").blocks == [.paragraph("a | b c | d")])
        #expect(MarkdownDocument("a | b\n--- | invalid").blocks == [.paragraph("a | b --- | invalid")])
        #expect(MarkdownDocument("| a | b |\n| --- |").blocks == [.paragraph("| a | b | | --- |")])
    }

    @Test("Native inline Markdown retains bold, italic, strike and code styling")
    func inlineStyles() {
        let text = MarkdownInline.attributed("**bold** *italic* ~~strike~~ `code`")
        #expect(String(text.characters) == "bold italic strike code")
        #expect(text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(text.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        #expect(text.runs.contains { $0.inlinePresentationIntent?.contains(.strikethrough) == true })
        #expect(text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    @Test("Only HTTP(S) links without embedded credentials may open a browser tab")
    func safeLinks() throws {
        for value in ["https://example.com/a?q=test#part", "http://localhost:8080/", "HTTPS://example.com/"] {
            #expect(MarkdownInline.safeLink(try #require(URL(string: value))) != nil)
        }
        for value in ["javascript:alert(1)", "data:text/html,hello", "file:///etc/passwd", "mailto:a@example.com", "ftp://example.com", "//example.com", "/relative", "https://user:secret@example.com", "https://user@example.com", "https://@example.com", "https:example.com"] {
            #expect(MarkdownInline.safeLink(try #require(URL(string: value))) == nil)
        }
    }

    @Test("Images become alt text, unsafe links lose actions, and HTML remains inert text")
    func sanitizeInlineActions() {
        let text = MarkdownInline.attributed("![remote alt](https://example.com/image.png) [unsafe](javascript:alert) [secret](https://name:password@example.com) [safe](https://example.com) <script>alert(1)</script>")
        #expect(String(text.characters).contains("remote alt unsafe secret safe"))
        #expect(String(text.characters).contains("<script>alert(1)</script>"))
        #expect(text.runs.allSatisfy { $0.imageURL == nil })
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com"])
    }

    @Test("Plain text removes formatting while retaining readable lists and code")
    func plainText() {
        let document = MarkdownDocument("# **Title**\n\n- [x] *Done*\n\n```swift\nlet value = 1\n```")
        #expect(document.plainText == "Title\n\n• [x] Done\n\nlet value = 1")
    }

    @Test("Excessive nesting is bounded and preserves the remaining response")
    func boundedNesting() {
        let document = MarkdownDocument(String(repeating: "> ", count: 100) + "Still readable")
        #expect(!document.blocks.isEmpty)
        #expect(document.plainText.contains("Still readable"))
    }
}
