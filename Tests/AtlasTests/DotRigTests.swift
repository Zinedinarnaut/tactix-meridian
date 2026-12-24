#if ATLAS_RUST_DOT
import Foundation
import Testing
@testable import Atlas

@Suite("Dot streaming request compatibility")
struct DotRigTests {
    /// Compare the production encoder with the Swift reference as JSON.
    /// Every role, source number, token cap and omitted field must agree.
    private func compare(_ request: AppleAssistantRequest) async throws {
        let payload = try GroqChatPayload(request)
        let body = try await GroqAssistantClient.encoded(payload)
        let expected = try JSONEncoder().encode(payload)
        let actualObject = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
        let expectedObject = try #require(JSONSerialization.jsonObject(with: expected) as? NSDictionary)
        #expect(actualObject == expectedObject)
    }

    @Test func chatHistoryAndClippedEvidence() async throws {
        for effort in ReasoningEffort.allCases {
            var request = AppleAssistantRequest(prompt: "Explain 🙂\n\"hello\"",
                history: [AssistantMessage(role: .user, content: "Last question"),
                          AssistantMessage(role: .assistant, content: "Previous answer")],
                context: nil, memories: [], agent: false, effort: effort)
            try await compare(request)
            request.fastConversation = true
            try await compare(request)
            request.context = PageContext(title: "Hidden", url: "https://example.org/",
                                          text: String(repeating: "📙", count: 2_000))
            try await compare(request)
        }
    }

    @Test func researchSpecialistsAndSynthesis() async throws {
        let hit = try #require(AtlasSearchHit(title: "Source", url: URL(string: "https://example.org"),
                                               excerpt: String(repeating: "evidence ", count: 600)))
        var request = AppleAssistantRequest(prompt: "Summarize", history: [], context: nil,
                                            memories: [], agent: false, effort: .high)
        for role in [ResearchInput.Role.analyst, .reviewer, .synthesis, .search, .report] {
            request.research = .init(role: role, results: [hit],
                                     briefs: role == .synthesis ? ["Analysis", "Review"] : [])
            try await compare(request)
        }
    }

    @Test func imageUsesTheExistingVisualEncoder() async throws {
        var request = AppleAssistantRequest(prompt: "Describe this", history: [],
                                            context: nil, memories: [], agent: false)
        request.imageJPEG = Data([0xff, 0xd8, 0xff, 0xd9])
        try await compare(request)
    }
}
#endif
