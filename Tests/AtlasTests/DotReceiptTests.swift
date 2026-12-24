import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot reactions and read status")
struct DotReceiptTests {
    @Test func oneRequestReactsAndRestoresWithoutLeakingMarkupIntoHistory() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let model = WorkspaceTestModel("[[celebrate]]\nCongratulations!", f.overlap)
        let assistant = AssistantStore(defaults: f.defaults, vault: f.vault, appleClient: model,
                                       groqClient: f.groq, searchClient: f.search)
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: assistant)
        #expect(dot.send("I passed my exam!"))
        let id = try #require(dot.messages.first?.id)
        let pending = try #require(dot.receipt(for: id))
        #expect(pending.readAt == nil && pending.reaction == nil)
        try await f.wait { !dot.isRunning }
        #expect(model.requests.count == 1)
        #expect(model.requests.first?.prompt.contains(DotReaction.hint) == true)
        #expect(dot.messages.last?.content == "Congratulations!")
        let read = try #require(dot.receipt(for: id)?.readAt)
        #expect(dot.receipt(for: id)?.reaction == .celebrate)
        #expect(!dot.receiptRelayed(id))
        #expect(dot.send("Thank you"))
        try await f.wait { !dot.isRunning }
        #expect(model.requests.last?.history.last?.content == "Congratulations!")
        dot.stop()
        dot.start(assistant: assistant)
        #expect(dot.receipt(for: id)?.readAt == read)
        #expect(dot.receipt(for: id)?.reaction?.emoji == "🎉")
        assistant.clearConversationHistory()
        #expect(dot.receipt(for: id) == nil)
        dot.stop()
    }

    @Test func progressAndFailedRunsNeverProduceReadReceipts() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault, runner: { _, _, update in
            update(.progress("Thinking…"))
            update(.snapshot("  "))
            try await Task.sleep(for: .milliseconds(20))
            throw AssistantError.incompleteStream
        })
        dot.start(assistant: f.store)
        #expect(dot.send("Hi"))
        let id = try #require(dot.messages.first?.id)
        try await f.wait { !dot.isRunning || dot.messages.last?.content == "  " }
        #expect(dot.receipt(for: id)?.readAt == nil)
        try await f.wait { !dot.isRunning }
        #expect(dot.receipt(for: id) == nil)
        dot.stop()
    }

    @Test func noHistoryAndVoiceStayPrivate() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        f.store.configuration.saveConversationHistory = false
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        #expect(dot.send("Just this once"))
        try await f.wait { !dot.isRunning }
        let id = try #require(dot.messages.first?.id)
        #expect(dot.receipt(for: id)?.readAt != nil)
        #expect(dot.send("Live call", voice: true))
        try await f.wait { !dot.isRunning }
        let voice = try #require(dot.messages.last(where: { $0.role == .user })?.id)
        #expect(dot.receipt(for: voice) == nil)
        #expect(f.apple.requests.last?.prompt.contains(DotReaction.hint) == false)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.isEmpty && dot.receipt(for: id) == nil)
        dot.stop()
    }

    @Test func stripsOnlyExplicitSupportedReactionLines() throws {
        let answer = "[[support]]\n\nI'm here."
        #expect(DotReaction.extract(answer).body == "I'm here.")
        #expect(DotReaction.extract(answer).kind == .support)
        for prefix in ["[", "[[", "[[sup", "[[support]]", "[[support]]\n"] {
            #expect(DotReaction.extract(prefix, streaming: true).body.isEmpty)
        }
        for text in ["[[unknown]]\nHi", "[[love]]", "[[love]] is a link", "[[read]]\nHi", "`[[wow]]`"] {
            #expect(DotReaction.extract(text).body == text)
            #expect(DotReaction.extract(text).kind == nil)
        }
    }

    @Test func metadataWireHasNoFreeFormFields() throws {
        for kind in DotSignal.Kind.allCases {
            let signal = DotSignal(id: UUID(), kind: kind)
            let data = try JSONEncoder().encode(signal)
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
            #expect(Set(fields.keys) == ["id", "kind"])
            #expect(data.count <= 256)
            #expect(try JSONDecoder().decode(DotSignal.self, from: data) == signal)
        }
    }
}
