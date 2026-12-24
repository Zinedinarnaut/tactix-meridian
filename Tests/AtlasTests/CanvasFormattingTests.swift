import AppKit
import Testing
@testable import Atlas

@Suite("Canvas formatting")
struct CanvasFormattingTests {
    private let caret = NSRange(location: 0, length: 0)

    @Test func pairedMarkersPreserveExactUTF16SelectionAndToggle() throws {
        let original = "Hi 👩🏽‍💻 café — see you soon!"
        let selection = (original as NSString).range(of: "👩🏽‍💻 café")
        for command in [CanvasFormat.bold, .italic, .strike, .code] {
            var doc = CanvasDocument(title: "Test", text: original)
            let selected = try command.apply(to: &doc, selection: selection)
            #expect((doc.text as NSString).substring(with: selected) == "👩🏽‍💻 café")
            #expect(CanvasFormat.active(doc.text, selection: selected).contains(command))
            let restored = try command.apply(to: &doc, selection: selected)
            #expect(restored == selection)
            #expect(doc.text == original)
            doc.move(by: -1)
            #expect(doc.current.label == command.rawValue)
            doc.move(by: -1)
            #expect(doc.text == original)
        }
    }

    @Test func cursorAndEmptyDocument() throws {
        var doc = CanvasDocument(title: "Test", text: "")
        var selection = try CanvasFormat.bold.apply(to: &doc, selection: caret)
        #expect(doc.text == "****")
        #expect(selection == NSRange(location: 2, length: 0))
        selection = try CanvasFormat.bold.apply(to: &doc, selection: selection)
        #expect(doc.text.isEmpty)
        selection = try CanvasFormat.title.apply(to: &doc, selection: selection)
        #expect(doc.text == "# ")
        #expect(selection.location == 2 && selection.length == 0)
        doc.type("# First\n")
        selection = try CanvasFormat.list.apply(to: &doc, selection: NSRange(location: 8, length: 0))
        #expect(doc.text == "# First\n- ")
        #expect(selection.location == 10)
    }

    @Test func nestedFormattingPreservesOtherTraits() throws {
        var doc = CanvasDocument(title: "Draft", text: "Hello 🌏 World!")
        var range = (doc.text as NSString).range(of: "🌏 World")
        range = try CanvasFormat.bold.apply(to: &doc, selection: range)
        range = try CanvasFormat.italic.apply(to: &doc, selection: range)
        #expect(doc.text == "Hello **_🌏 World_**!")
        let active = CanvasFormat.active(doc.text, selection: range)
        #expect(active.contains(.bold) && active.contains(.italic))
        range = try CanvasFormat.bold.apply(to: &doc, selection: range)
        #expect(doc.text == "Hello _🌏 World_!")
        #expect((doc.text as NSString).substring(with: range) == "🌏 World")
        _ = try CanvasFormat.italic.apply(to: &doc, selection: range)
        #expect(doc.text == "Hello 🌏 World!")
    }

    @Test func lineStylesReplaceEachOtherPreservingBlankLinesAndSelection() throws {
        var doc = CanvasDocument(title: "Draft", text: "🎨 Art\r\n\r\nStyle\r\nWork")
        var range = (doc.text as NSString).range(of: "🎨 Art\r\n\r\nStyle")
        range = try CanvasFormat.numbered.apply(to: &doc, selection: range)
        #expect(doc.text == "1. 🎨 Art\r\n\r\n2. Style\r\nWork")
        #expect((doc.text as NSString).substring(with: range) == "🎨 Art\r\n\r\n2. Style")
        range = try CanvasFormat.task.apply(to: &doc, selection: range)
        #expect(doc.text == "- [ ] 🎨 Art\r\n\r\n- [ ] Style\r\nWork")
        range = try CanvasFormat.quote.apply(to: &doc, selection: range)
        #expect(doc.text == "> 🎨 Art\r\n\r\n> Style\r\nWork")
        range = try CanvasFormat.subheading.apply(to: &doc, selection: range)
        #expect(doc.text == "### 🎨 Art\r\n\r\n### Style\r\nWork")
        range = try CanvasFormat.body.apply(to: &doc, selection: range)
        #expect(doc.text == "🎨 Art\r\n\r\nStyle\r\nWork")
        #expect(range.location == 0)
    }

    @Test func invalidUnicodeSelectionFailsWithoutWriting() throws {
        var doc = CanvasDocument(title: "Test", text: "🌏 Shape")
        let bad = NSRange(location: 1, length: 2)
        #expect(throws: CanvasEditError.stale) { try CanvasFormat.list.apply(to: &doc, selection: bad) }
        #expect(doc.text == "🌏 Shape")
    }

    @Test func linksAreValidatedAndCanBeUpdatedOrRemoved() throws {
        var doc = CanvasDocument(title: "Test", text: "Read this text.")
        var draft = try CanvasLink(document: doc, selection: (doc.text as NSString).range(of: "this"))
        draft.url = "javascript:alert(1)"
        #expect(!draft.valid)
        draft.url = "https://example.org/welcome"
        let selected = try draft.apply(to: &doc)
        #expect(doc.text == "Read [this](https://example.org/welcome) text.")
        #expect(throws: CanvasEditError.stale) { try draft.apply(to: &doc) }
        var edit = try CanvasLink(document: doc, selection: selected)
        #expect(edit.url == "https://example.org/welcome")
        #expect(edit.existing)
        edit.title = "📖 more"
        edit.url = "https://example.org/another"
        let updated = try edit.apply(to: &doc)
        #expect(doc.text == "Read [📖 more](https://example.org/another) text.")
        let remove = try CanvasLink(document: doc, selection: updated)
        _ = try remove.apply(to: &doc, removing: true)
        #expect(doc.text == "Read 📖 more text.")
    }

    @Test func codeIndentationAndComments() throws {
        let source = "let one = 1\n  print(one)\n"
        var code = CanvasDocument(title: "Test", text: source, language: "Swift")
        var range = NSRange(location: 0, length: source.utf16.count)
        range = try CanvasFormat.indent.apply(to: &code, selection: range)
        #expect(code.text == "    let one = 1\n      print(one)\n")
        range = try CanvasFormat.outdent.apply(to: &code, selection: range)
        #expect(code.text == source)
        range = try CanvasFormat.comment.apply(to: &code, selection: range)
        #expect(code.text == "// let one = 1\n  // print(one)\n")
        _ = try CanvasFormat.comment.apply(to: &code, selection: range)
        #expect(code.text == source)
        #expect(code.language == "Swift")
    }

    @MainActor @Test func textKitRendersStylesWithoutChangingSource() throws {
        let source = "# Title\n**bold** _italic_ ~~gone~~ `code` [Link](https://example.org)"
        let storage = NSTextStorage(string: source)
        CanvasTypography.style(storage, region: NSRange(location: 0, length: storage.length))
        func font(_ label: String) throws -> NSFont {
            try #require(storage.attribute(.font, at: (source as NSString).range(of: label).location, effectiveRange: nil) as? NSFont)
        }
        #expect(storage.string == source)
        #expect(try font("Title").pointSize > 20)
        #expect(try font("bold").fontDescriptor.symbolicTraits.contains(.bold))
        #expect(try font("italic").fontDescriptor.symbolicTraits.contains(.italic))
        #expect(try font("code").isFixedPitch)
        #expect(storage.attribute(.strikethroughStyle, at: (source as NSString).range(of: "gone").location, effectiveRange: nil) != nil)
        #expect(storage.attribute(.underlineStyle, at: (source as NSString).range(of: "Link").location, effectiveRange: nil) != nil)
    }

    @MainActor @Test func shortcutsRespectEditingMode() {
        #expect(CanvasTextView.command(key: "b", flags: .command, language: nil) == .bold)
        #expect(CanvasTextView.command(key: "i", flags: .command, language: nil) == .italic)
        #expect(CanvasTextView.command(key: "k", flags: .command, language: nil) == .link)
        #expect(CanvasTextView.command(key: "b", flags: .command, language: "Python") == nil)
        #expect(CanvasTextView.command(key: "]", flags: .command, language: "Python") == .indent)
        #expect(CanvasTextView.command(key: "/", flags: .command, language: "Python") == .comment)
        #expect(CanvasTextView.command(key: "x", flags: .command, language: nil) == nil)
    }
}
