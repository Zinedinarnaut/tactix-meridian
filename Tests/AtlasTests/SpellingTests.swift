import AppKit
import SwiftUI
import Testing
@testable import Atlas

@Suite("Conservative native draft spelling", .serialized)
struct SpellingTests {
    @Test @MainActor func uniqueSpellingEditsRetainUnicodeAndMapSelections() async {
        let text = "😀 pleese fix teh speling today."
        let provider = SpellingFixture(text: text, proposals: ["pleese": ["please"], "teh": ["the"], "speling": ["spelling"]])
        let result = await SpellingService(provider: provider).correct(text)
        #expect(result.text == "😀 please fix the spelling today.")
        #expect(result.changeCount == 3)
        let originalSelection = (text as NSString).range(of: "today")
        #expect(result.mappingSelection(originalSelection) == (result.text as NSString).range(of: "today"))
        #expect(provider.languages == ["fixture-language"])
    }

    @Test @MainActor func ambiguousSuggestionsAndProperNamesAreUnchanged() async {
        let text = "Alce uses ctOS and doThng with teh and pleese."
        let provider = SpellingFixture(text: text, proposals: ["Alce": ["Alice"], "ctOS": ["cos"], "doThng": ["doing"], "teh": ["the", "ten"], "pleese": ["please"]])
        let result = await SpellingService(provider: provider).correct(text)
        #expect(result.text == "Alce uses ctOS and doThng with teh and please.")
        #expect(result.changeCount == 1)
    }

    @Test @MainActor func URLsEmailsHostsPortsAndIdentifiersAreProtectedAsWholeTokens() async {
        let text = "pleese inspect https://teh.example/path?q=teh hello@teh.com teh.local localhost:8790/teh file_teh.swift doThng(tez) and teh."
        let provider = SpellingFixture(text: text, proposals: ["pleese": ["please"], "teh": ["the"], "doThng": ["doing"], "tez": ["test"]])
        let result = await SpellingService(provider: provider).correct(text)
        #expect(result.text == "please inspect https://teh.example/path?q=teh hello@teh.com teh.local localhost:8790/teh file_teh.swift doThng(tez) and the.")
        #expect(result.changeCount == 2)
    }

    @Test @MainActor func inlineCodeAndClosedOrUnfinishedFencesAreUntouched() async {
        let text = "pleese read `teh` and ``teh `code` here``\n```swift\nlet teh = 1\n```\npleese\n~~~text\nteh"
        let provider = SpellingFixture(text: text, proposals: ["pleese": ["please"], "teh": ["the"]])
        let result = await SpellingService(provider: provider).correct(text)
        #expect(result.text == "please read `teh` and ``teh `code` here``\n```swift\nlet teh = 1\n```\nplease\n~~~text\nteh")
        #expect(result.changeCount == 2)
    }

    @Test @MainActor func unsupportedLanguageAndOverlongDraftDoNotCallTheChecker() async {
        let foreign = SpellingFixture(text: "bonjour le monde", proposals: ["bonjour": ["bonfire"]], accepts: false)
        let result = await SpellingService(provider: foreign).correct("bonjour le monde")
        #expect(result.text == "bonjour le monde" && result.edits.isEmpty)
        #expect(foreign.languages.isEmpty)
        let text = "a" + String(repeating: "\u{0301}", count: 40_000)
        let long = SpellingFixture(text: text, proposals: [:])
        let unchanged = await SpellingService(provider: long).correct(text)
        #expect(unchanged.text == text && unchanged.edits.isEmpty)
        #expect(long.languages.isEmpty)
    }

    @Test @MainActor func malformedRangesAndWordRewritesAreRejected() async {
        let text = "pleese read this"
        let provider = SpellingFixture(text: text, proposals: [:])
        provider.extra = [SpellingCandidate(range: NSRange(location: NSNotFound, length: 1), alternatives: ["please"]),
            SpellingCandidate(range: NSRange(location: 1, length: Int.max), alternatives: ["please"]),
            SpellingCandidate(range: NSRange(location: 0, length: 6), alternatives: ["otherwise"])]
        let result = await SpellingService(provider: provider).correct(text)
        #expect(result.text == text && result.edits.isEmpty)
    }

    @Test @MainActor func systemLanguageDetectionDeclinesConfidentForeignProse() {
        #expect(!NativeSpellingProvider().canCheck("Bonjour, je voudrais comprendre cet article et ses idées principales.", language: "en_US"))
        #expect(NativeSpellingProvider().canCheck("Please explain this article and summarize the main ideas clearly.", language: "en_US"))
    }

    @Test @MainActor func automaticCheckingFiltersProtectedWordsWithoutVetoingManualEdits() {
        _ = NSApplication.shared
        let view = SpellingTextView(frame: .zero)
        view.string = "https://teh.example/path?q=teh and `teh`"
        let range = (view.string as NSString).range(of: "teh")
        let correction = NSTextCheckingResult.correctionCheckingResult(range: range, replacementString: "the")
        #expect(view.filteredCheckingResults([correction]).isEmpty)
        view.insertText("userchosen", replacementRange: range)
        #expect(view.string.hasPrefix("https://userchosen.example/"))
    }

    @Test @MainActor func externalTextUpdatesPreserveSelectionAndDoNotRewriteMarkedText() {
        _ = NSApplication.shared
        let view = SpellingTextView(frame: .zero)
        view.string = "😀 speling here"
        view.setSelectedRange((view.string as NSString).range(of: "here"))
        #expect(view.applyExternalText("😀 spelling here"))
        #expect(view.selectedRange() == (view.string as NSString).range(of: "here"))
        let selection = view.selectedRange()
        #expect(!view.applyExternalText(view.string))
        #expect(view.selectedRange() == selection)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.setMarkedText("漢", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        #expect(view.hasMarkedText())
        let composing = view.string
        #expect(!view.applyExternalText("a competing update"))
        #expect(view.string == composing)
        view.unmarkText()
    }

    @Test @MainActor func bindingPublishesCommittedTextAndReturnSubmitsWithoutChangingIt() {
        _ = NSApplication.shared
        let box = SpellingBindingFixture()
        let editor = SpellingDraftEditor(text: Binding(get: { box.text }, set: { box.text = $0 }), focused: Binding(get: { box.focused }, set: { box.focused = $0 }), onSubmit: { box.submissions += 1 })
        let coordinator = editor.makeCoordinator()
        let view = SpellingTextView(frame: .zero)
        view.string = "Committed text"
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        #expect(box.text == "Committed text")
        #expect(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(box.submissions == 1 && view.string == "Committed text")
    }

    @Test @MainActor func editorHeightRespectsItsLineLimits() {
        _ = NSApplication.shared
        let view = SpellingEditorScrollView()
        view.editor.font = .systemFont(ofSize: 13.5)
        view.minLines = 1; view.maxLines = 6
        view.editor.string = Array(repeating: "A line of text", count: 12).joined(separator: "\n")
        let line = view.editor.layoutManager!.defaultLineHeight(for: view.editor.font!)
        #expect(view.height(for: 300) <= ceil(line * 6))
        view.maxLines = 1
        #expect(view.height(for: 300) == ceil(line))
    }
}

@MainActor private final class SpellingFixture: SpellingProviding {
    let preferredLanguage = "fixture-language"
    let text: String
    let proposals: [String: [String]]
    let accepts: Bool
    var languages: [String] = []
    var extra: [SpellingCandidate] = []
    init(text: String, proposals: [String: [String]], accepts: Bool = true) { self.text = text; self.proposals = proposals; self.accepts = accepts }
    func canCheck(_ text: String, language: String) -> Bool { accepts }
    func candidates(in text: String, language: String) async -> [SpellingCandidate] {
        languages.append(language)
        let string = text as NSString
        var result = extra
        for (word, alternatives) in proposals {
            var start = 0
            while start < string.length {
                let range = string.range(of: word, range: NSRange(location: start, length: string.length - start))
                if range.location == NSNotFound { break }
                result.append(SpellingCandidate(range: range, alternatives: alternatives)); start = NSMaxRange(range)
            }
        }
        return result
    }
}
@MainActor private final class SpellingBindingFixture {
    var text = ""
    var focused = false
    var submissions = 0
}
