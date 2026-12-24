import Foundation
import Testing
@testable import Atlas

@Suite("Canvas document editing")
struct CanvasEditingTests {
    private let caret = NSRange(location: 0, length: 0)

    @Test func typingBatchesButChangesIdentityAndBranches() throws {
        var doc = CanvasDocument(title: "Draft", text: "before")
        let now = Date()
        doc.type("a", now: now)
        let first = doc.current.id
        doc.type("abc", now: now.addingTimeInterval(1))
        #expect(doc.current.id != first)
        #expect(doc.revisions.count == 2)
        doc.type("more", now: now.addingTimeInterval(5))
        doc.move(by: -1)
        #expect(doc.text == "abc")
        #expect(doc.canGoForward)
        doc.rename(" Better draft ")
        let restored = try JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(doc))
        #expect(restored == doc)
        #expect(restored.title == "Better draft")
        doc.type("branch")
        #expect(!doc.canGoForward)
        doc.move(by: -1)
        #expect(doc.text == "abc")
        doc.move(by: -1)
        #expect(doc.text == "before")
        doc.move(by: 1)
        #expect(doc.text == "abc")
    }

    @Test func corruptedCursorCannotReachViewAndHistoryIsBounded() throws {
        var doc = CanvasDocument(title: "", text: "original")
        for n in 1...30 { doc.record("\(n)", label: "Test", language: nil) }
        #expect(doc.revisions.count == 16)
        #expect(doc.text == "30")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc))
        var object = try #require(json as? [String: Any])
        object["index"] = 99
        let malformed = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(CanvasDocument.self, from: malformed) }
        let huge = String(repeating: "🍎", count: 140_000)
        doc.record(huge, label: "Paste", language: nil)
        doc.record(huge + "!", label: "Revise", language: nil)
        #expect(doc.revisions.count == 2)
        doc.move(by: -1)
        #expect(doc.text == huge)
    }

    @Test func selectedEditWithEmojiAndMissingContextBudget() throws {
        let head = "private" + String(repeating: "z", count: 400)
        let tail = String(repeating: "a", count: 400) + "confidential"
        var doc = CanvasDocument(title: "Essay", text: head + "👋 world" + tail)
        let range = (doc.text as NSString).range(of: "👋 world")
        let request = try CanvasEditRequest(document: doc, selection: range, instruction: "Rewrite")
        #expect(request.text == "👋 world")
        let prompt = try request.prompt(byteLimit: 5_000)
        #expect(!prompt.contains("private") && !prompt.contains("confidential"))
        #expect(throws: CanvasEditError.tooLong) { try request.prompt(byteLimit: 100) }
        var batch = try CanvasReview(request: request, response: "🌏", document: doc)
        try batch.apply(try #require(batch.suggestions.first), to: &doc)
        #expect(doc.text == head + "🌏" + tail)
        #expect(batch.suggestions.isEmpty)
    }

    @Test func cannotApplyModelResultAfterTyping() throws {
        var doc = CanvasDocument(title: "Test", text: "One")
        let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Rewrite")
        var edits = try CanvasReview(request: request, response: "Two", document: doc)
        let suggestion = try #require(edits.suggestions.first)
        doc.type("New text")
        #expect(throws: CanvasEditError.stale) { try edits.apply(suggestion, to: &doc) }
        #expect(throws: CanvasEditError.stale) { try CanvasReview(request: request, response: "Two", document: doc) }
        #expect(doc.text == "New text")
    }

    @Test func reviewRequiresUniqueMatchesAndReindexesEdits() throws {
        var doc = CanvasDocument(title: "Draft", text: "cat cat this dog and fish")
        let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Review", review: true)
        let answer = """
        ```json
        [{"original":"cat","replacement":"rat","comment":"Repeated"},
         {"original":"this dog","replacement":"🐶","comment":"Shorten"},
         {"original":"dog","replacement":"hound","comment":"Overlaps"},
         {"original":"fish","replacement":"shark","comment":"Specific"}]
        ```
        """
        var batch = try CanvasReview(request: request, response: answer, document: doc)
        #expect(batch.suggestions.map(\.original) == ["this dog", "fish"])
        try batch.apply(try #require(batch.suggestions.first), to: &doc)
        try batch.apply(try #require(batch.suggestions.first), to: &doc)
        #expect(doc.text == "cat cat 🐶 and shark")
        doc.move(by: -1)
        #expect(doc.text == "cat cat 🐶 and fish")
        doc.move(by: -1)
        #expect(throws: CanvasEditError.invalidReview) { try request.suggestions(for: "hello", in: doc) }
        #expect(try request.suggestions(for: "[]", in: doc).isEmpty)
    }

    @Test func formattingRoundTripsAndTargetsFullLines() throws {
        var doc = CanvasDocument(title: "Draft", text: "One\nTwo 👋\nThree")
        let range = (doc.text as NSString).range(of: "Two 👋")
        let wrapped = try CanvasFormat.bold.apply(to: &doc, selection: range)
        #expect(doc.text == "One\n**Two 👋**\nThree")
        _ = try CanvasFormat.bold.apply(to: &doc, selection: wrapped)
        #expect(doc.text == "One\nTwo 👋\nThree")
        _ = try CanvasFormat.list.apply(to: &doc, selection: NSRange(location: 1, length: 6))
        #expect(doc.text == "- One\n- Two 👋\nThree")
    }

    @Test func portUpdatesLanguageAndTextInOneReversibleChange() throws {
        var doc = CanvasDocument(title: "Hello", text: "print(1)", language: "Python")
        let action = CanvasAction(title: "Port", instruction: "Port to JavaScript", targetLanguage: "JavaScript")
        let request = try action.request(document: doc, selection: NSRange(location: 3, length: 1))
        #expect(request.text == "print(1)")
        var batch = try CanvasReview(request: request, response: "```javascript\nconsole.log(1)\n```", document: doc)
        try batch.apply(try #require(batch.suggestions.first), to: &doc)
        #expect(doc.language == "JavaScript")
        #expect(doc.text == "console.log(1)")
        doc.move(by: -1)
        #expect(doc.text == "print(1)" && doc.language == "Python")
    }

    @Test func diffSeparatesIndependentChanges() {
        let diff = CanvasDiff(from: "A\nB\nC\nD\nE", to: "A\nX\nC\nY\nE")
        #expect(diff.rows.filter { $0.kind == .removed }.map(\.text) == ["B", "D"])
        #expect(diff.rows.filter { $0.kind == .added }.map(\.text) == ["X", "Y"])
        #expect(diff.rows.filter { $0.kind == .unchanged }.map(\.text) == ["A", "C", "E"])
        let deleted = CanvasDiff(from: "A", to: "")
        #expect(deleted.rows == [.init(kind: .removed, text: "A")])
    }

    @MainActor @Test func longEditsRespectBudgetAndPreserveBoundaries() async throws {
        let paragraph = String(repeating: "A line with a quote \"like this\" 🍎. ", count: 12)
        let source = "    " + Array(repeating: paragraph, count: 7).joined(separator: "\n\n") + "\n"
        let doc = CanvasDocument(title: "Long", text: source)
        let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Tidy punctuation")
        let count = try CanvasRevisionEngine.callCount(request, byteLimit: 1_700)
        #expect(count > 1 && count <= 12)
        var sent = 0
        let answer = try await CanvasRevisionEngine.generate(request, byteLimit: 1_700) { prompt in
            sent += 1
            #expect(prompt.utf8.count <= 1_700)
            let line = try #require(prompt.split(separator: "\n").last)
            let input = try JSONDecoder().decode([String: String].self, from: Data(line.utf8))
            return try #require(input["passage"])
        }
        #expect(sent == count)
        #expect(answer == source)
    }

    @MainActor @Test func longCodeAndExcessiveRequestsStopBeforeSending() async throws {
        for doc in [CanvasDocument(title: "Code", text: String(repeating: "print(1)\n", count: 500), language: "Python"),
                    CanvasDocument(title: "Draft", text: String(repeating: "A paragraph. ", count: 2_000))] {
            let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Tidy")
            var sent = false
            do {
                _ = try await CanvasRevisionEngine.generate(request, byteLimit: 1_700) { _ in
                    sent = true
                    return "unused"
                }
                Issue.record("A source outside the edit budget was accepted")
            } catch { #expect(error as? CanvasEditError == .tooLong) }
            #expect(!sent)
        }
    }

    @MainActor @Test func multiPartReviewParsesOnlyValidSuggestionsAndFailsOnError() async throws {
        let doc = CanvasDocument(title: "Text", text: (0..<160).map { "Example paragraph [\($0)]." }.joined(separator: "\n"))
        let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Review", review: true)
        let answer = try await CanvasRevisionEngine.generate(request, byteLimit: 1_700) { prompt in
            let line = try #require(prompt.split(separator: "\n").last)
            let input = try JSONDecoder().decode([String: String].self, from: Data(line.utf8))
            let first = try #require(input["passage"]?.split(separator: "\n").first)
            return #"[{"original":"\#(first)","replacement":"Better","comment":"Shorter"}]"#
        }
        let suggestions = try request.suggestions(for: answer, in: doc)
        #expect(suggestions.count > 1 && suggestions.count <= 5)
        var count = 0
        do {
            _ = try await CanvasRevisionEngine.generate(request, byteLimit: 1_700) { _ in
                count += 1
                if count == 2 { throw CancellationError() }
                return "[]"
            }
            Issue.record("Cancellation should discard all model output")
        } catch { #expect(error is CancellationError) }
        #expect(count == 2)
        #expect(doc.revisions.count == 1)
    }

    @Test func emptyDocumentCanStartFromAPrompt() throws {
        var doc = CanvasDocument(title: "New", text: "")
        let request = try CanvasEditRequest(document: doc, selection: caret, instruction: "Write a title")
        var batch = try CanvasReview(request: request, response: "# Heading", document: doc)
        try batch.apply(try #require(batch.suggestions.first), to: &doc)
        #expect(doc.text == "# Heading")
        doc.move(by: -1)
        #expect(doc.text.isEmpty)
    }
}
