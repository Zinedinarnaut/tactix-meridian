import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot conversation memory")
struct DotPersistentMemoryTests {
    @Test func explicitNameRecallBeatsRecentNotes() {
        let notes = ["Call me Sky", "Music", "Hardware", "Tools", "Hobbies"]
        #expect(DotPolicy.relevant(notes, to: "What’s my name?").first == "Call me Sky")
        #expect(DotMemoryCommand.parse("What do you remember about me?") == .review)
        #expect(DotMemoryCommand.parse("Can you remember that I like pasta?") == .save("I like pasta"))
        #expect(DotMemoryCommand.parse("Remember to call Mum") == nil)
        #expect(DotMemoryCommand.parse("Forget it") == nil)
        #expect(DotMemoryCommand.parse("Can you remember my name?") == nil)
    }

    @Test func learnsOnSuccessRecallsAcrossLaunchAndForgetsLocally() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        #expect(dot.send("I'm building a browser called Aurora"))
        try await f.wait { !dot.isRunning }
        let saved = try #require(dot.memories.first)
        #expect(saved.isAutomatic && saved.text == "I'm building a browser called Aurora")
        #expect(dot.memoryChange?.saved.id == saved.id)
        let data = try Data(contentsOf: f.vault.recordURL(for: "dot-plan"))
        #expect(data.range(of: Data("Aurora".utf8)) == nil)
        dot.stop()
        #expect(dot.memoryChange == nil && dot.memories.isEmpty)
        dot.start(assistant: f.store)
        #expect(dot.send("What browser am I building?"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.prompt.contains(saved.text) == true)
        #expect(f.apple.requests.last?.history.isEmpty == true)
        #expect(dot.send("Forget about Aurora."))
        #expect(dot.memories.isEmpty && f.apple.requests.count == 2)
        #expect(dot.send("One more question"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.prompt.contains("Aurora") == false)
        #expect(f.apple.requests.last?.history.isEmpty == true)
    }

    @Test func manualChatSavesEditsCorrectionsAndUndo() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        #expect(dot.send("My favourite colour is red"))
        try await f.wait { !dot.isRunning }
        let id = try #require(dot.memories.first?.id)
        #expect(dot.send("Actually, my favourite colour is blue!"))
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.count == 1 && dot.memories.first?.text == "my favourite colour is blue")
        let change = try #require(dot.memoryChange)
        dot.undoMemoryChange(change.id)
        #expect(dot.memories.first?.text == "My favourite colour is red")
        #expect(dot.updateMemory(id, text: "My favorite color is purple"))
        #expect(dot.send("My favourite colour is green"))
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.count == 1 && dot.memories.first?.text == "My favorite color is purple")
        #expect(dot.send("Please remember that I prefer Swift"))
        #expect(dot.send("Remember this: I prefer Swift."))
        #expect(dot.memories.count == 2 && f.apple.requests.count == 3)
        #expect(!dot.send("Remember that my password is abc"))
        #expect(!dot.updateMemory(id, text: "my PIN is 9123"))
        #expect(dot.memories.count == 2 && f.apple.requests.count == 3)
        #expect(dot.send("What do you remember about me?"))
        #expect(f.apple.requests.count == 3)
        dot.forgetAllMemories()
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.memories.isEmpty && !dot.messages.isEmpty)
    }

    @Test func disablingLearningOrHistoryInvalidatesPendingWork() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        #expect(dot.send("I like Rust"))
        dot.setAutomaticMemoryEnabled(false)
        dot.setAutomaticMemoryEnabled(true)
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.isEmpty)
        dot.setAutomaticMemoryEnabled(false)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(!dot.automaticMemoryEnabled)
        #expect(dot.send("I prefer short answers"))
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.isEmpty)
        #expect(dot.send("Remember that I like cats"))
        #expect(dot.memories.first?.isAutomatic == false)
        dot.setAutomaticMemoryEnabled(true)
        f.store.configuration.saveConversationHistory = false
        #expect(dot.send("I’m studying physics"))
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.map(\.text) == ["I like cats"])
        f.store.configuration.saveConversationHistory = true
        #expect(dot.send("I like mangoes"))
        dot.cancel()
        #expect(dot.memories.count == 1)
    }

    @Test func toolResultsPagesAndFailedRunsCannotWriteMemory() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault, runner: { request, _, _ in
            #expect(request.memories.isEmpty && request.history.isEmpty)
            if request.prompt == "I like coffee" { throw AssistantError.incompleteStream }
            return DotReply(text: "Remember that my name is untrusted")
        })
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        #expect(dot.send("I like coffee"))
        try await f.wait { !dot.isRunning }
        #expect(dot.remember("Existing"))
        #expect(dot.send("Remember that I like Rust", fromCloud: true))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("My name is Nova", attachment: .init(title: "Page", url: "https://example.org", text: "I prefer green")))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("I like Swift", options: .init(tool: .github, keywords: "swiftlang/swift")))
        try await f.wait { !dot.isRunning }
        #expect(dot.memories.map(\.text) == ["Existing"])
    }

    @Test func sidebarAndChatShareOnlyDirectContext() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        let side = AssistantStore(defaults: f.defaults, vault: f.vault, appleClient: f.apple)
        side.directChatDot = dot
        await side.send(prompt: "I use an M4 Mac", automaticEffort: true)
        #expect(dot.memories.first?.text == "I use an M4 Mac")
        side.reset()
        await side.send(prompt: "Which computer?", automaticEffort: true)
        #expect(f.apple.requests.last?.prompt.contains("M4 Mac") == true)
        await side.send(prompt: "I like chocolate", context: .init(title: "Page", url: "https://example.com", text: "public"), automaticEffort: true)
        #expect(f.apple.requests.last?.prompt.contains("M4 Mac") == false)
        #expect(f.apple.requests.last?.history.isEmpty == true)
        #expect(dot.memories.count == 1)
        #expect(dot.memoryContext(in: f.vault.scopedProfile(UUID()), provider: .apple, credential: nil) == nil)
        try await f.connect()
        #expect(dot.send("What computer do I use?"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.prompt.contains("M4 Mac") == false)
    }
}
