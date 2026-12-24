import Testing
@testable import Atlas

@Suite("Mind map drafts")
struct MapDraftTests {
    @Test func branchLinesPreserveManualEditsAndOrder() {
        #expect(MapDraft.branches("  Start  \n\n  Next…\r\n\tStart\n  ") == ["Start", "Next…", "Start"])
    }

    @Test func suggestionsOnlyAppendNovelIdeasWithinCapacity() {
        let candidates = ["Topic", "A", "a", "New\nidea", "New idea", "  ", "Extra"]
        #expect(MapDraft.suggestions(candidates, topic: "TOPIC", draft: " a \n") == ["New idea", "Extra"])
        let nearlyFull = (1...49).map(String.init).joined(separator: "\n")
        #expect(MapDraft.suggestions(candidates, topic: "Topic", draft: nearlyFull) == ["A"])
        #expect(MapDraft.suggestions(candidates, topic: "Topic", draft: nearlyFull + "\n50").isEmpty)
    }
}
