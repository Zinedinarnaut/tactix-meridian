import Foundation
import Testing
@testable import Atlas

@Suite("Dot integration boundaries")
struct DotIntegrationsTests {
    @Test func untrustedRankingCannotInsertOrDuplicateNotes() {
        let notes = ["Jazz", "Basil", "Mango", "Morning"]
        #expect(DotRecall.select([2, 0], in: notes) == ["Mango", "Jazz"])
        #expect(DotRecall.select([], in: notes) == [])
        for indices in [[-1], [4], [0, 0], [0, 1, 2, 3]] {
            #expect(DotRecall.select(indices, in: notes) == nil)
        }
        let retained = ["I play guitar", "Call me Ash"]
        #expect(DotPolicy.relevant(retained, to: "What is my name?", ranked: []) == ["Call me Ash"])
        #expect(DotPolicy.relevant(retained, to: "Basil", ranked: ["I grow basil"]) == [])
        #expect(DotPolicy.relevant(retained, to: "Jazz", ranked: ["I play guitar"]) == ["I play guitar"])
    }

    @MainActor @Test func missingRuntimeUsesFallback() async {
        let recall = DotRecall(python: URL(fileURLWithPath: "/nonexistent/atlas-python"), script: nil)
        let notes = ["I grow basil"]
        let ranked = await recall.matches(notes, question: "What do I grow?")
        #expect(ranked == nil)
        #expect(DotRunner.memoryPrefix(["I like jazz", "I like tomatoes"], question: "What is Swift like?",
                                       base: "", byteLimit: 800, groq: true, ranked: ranked).isEmpty)
        #expect(DotPolicy.relevant(notes, to: "What do I grow?", ranked: ranked) == notes)
    }

    @Test func structuredRepliesKeepAtlasCitationsAndCodeActions() async throws {
        func prepare(_ text: String, citations: [URL?] = [], research: Bool = false) async throws -> PreparedMarkdown {
            try await PreparedMarkdown.prepare(.init(text: text, citations: citations, research: research),
                                               forDot: true, structured: true)
        }
        let document = try await prepare("## Hello\n\n- First\n- **Second**")
        #expect(document.structured != nil)
        let cited = try await prepare("Source [1]", citations: [URL(string: "https://example.org/")])
        #expect(cited.structured == nil)
        #expect(cited.citedNumbers == [1])
        let research = try await prepare("Work", research: true)
        #expect(research.structured == nil)
        for text in ["[site](https://example.org)", "![x](https://example.org/x)", "```swift\n42\n```",
                     "~~~swift\nlet x = 1\n~~~", String(repeating: "a", count: 24_577)] {
            let result = try await prepare(text)
            #expect(result.structured == nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_TEST_RECALL"] == "1"))
    func localMem0WithPgvector() async throws {
        let python = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/atlas/dot-memory-45/venv/bin/python")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Dot/recall.py")
        let recall = DotRecall(python: python, script: script)
        let notes = ["I grow tomatoes and basil", "I enjoy playing jazz guitar"]
        let initial = await recall.matches(notes, question: "How can I grow tomatoes and basil?", budget: 40)
        #expect(initial?.first == notes[0])
        // No shared keywords. This exercises real embedding recall.
        let music = await recall.matches(notes, question: "I love performing music", budget: 2)
        #expect(music?.first == notes[1])
        let unrelated = await recall.matches(notes, question: "Which kernel scheduling algorithm is fastest?", budget: 2)
        #expect(unrelated == [])
        let edited = await recall.matches(["I grow mint", notes[1]], question: "How do I grow mint?", budget: 2)
        #expect(edited?.first == "I grow mint")
        let forgotten = await recall.matches([notes[1]], question: "How do I grow mint?", budget: 2)
        #expect(forgotten == [])
        let secret = await recall.matches(["My password is example"], question: "What do you recall?", budget: 2)
        #expect(secret == nil)
    }
}
