import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot model, research and privacy")
struct DotRunnerTests {
    private let pair = [AssistantMessage(role: .user, content: "previous-question"),
                        AssistantMessage(role: .assistant, content: "previous-answer")]
    private let page = PageContext(title: "Page", url: "https://example.org/info", text: "excerpt-canary")

    @Test func chatRanksExplicitNotesAndStreamsWithoutTouchingAskAtlas() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        try await f.connect()
        f.store.draft = "Unsaved in Ask Atlas"
        let style = AssistantReplySettings(style: .friendly, instructions: "custom-style")
        try f.store.saveReplySettings(style, for: .groq, replacing: .init())
        f.store.chooseEffort(.high)
        let request = DotRequest(prompt: "Which browser do I use?", name: "Clare", provider: .groq,
                                 memories: ["My browser is Atlas", "old unrelated", "recent note", "newest note"],
                                 history: pair)
        var snapshots = [String]()
        let response = try await DotRunner.run(request, assistant: f.store) { event in
            if case .snapshot(let text) = event { snapshots.append(text) }
        }
        #expect(response.text == "cloud-answer")
        #expect(snapshots == ["Partial", response.text])
        let sent = try #require(f.groq.requests.first)
        #expect(sent.prompt.contains("Clare"))
        #expect(sent.prompt.contains("My browser is Atlas"))
        #expect(!sent.prompt.contains("old unrelated"))
        #expect(sent.prompt.contains("custom-style"))
        #expect(sent.prompt.hasSuffix(request.prompt))
        #expect(sent.history.map(\.content) == pair.map(\.content))
        #expect(sent.effort == .high)
        #expect(sent.context == nil && sent.memories.isEmpty && !sent.agent)
        #expect(f.store.messages.isEmpty && f.store.draft == "Unsaved in Ask Atlas")
        #expect(f.apple.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func swarmResearchUsesOnlyPublicKeywordsAndAttachesRealSources() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        try await f.connect()
        f.store.chooseEffort(.high)
        let request = DotRequest(prompt: "Find projects for my private question", name: "Clare", provider: .groq,
                                 options: .init(tool: .github, keywords: "swiftlang/swift", swarm: true),
                                 memories: ["private-memory"], history: pair, scheduled: true)
        let response = try await DotRunner.run(request, assistant: f.store) { _ in }
        #expect(await f.search.requests == ["github:swiftlang/swift"])
        #expect(response.research?.specialistsCompleted == 2)
        #expect(response.research?.sources.first?.publicURL?.absoluteString == "https://github.com/swiftlang/swift#readme")
        #expect(response.text == "cloud-answer [1]")
        #expect(f.groq.requests.count == 3 && f.overlap.peak == 2)
        #expect(f.groq.requests.allSatisfy {
            $0.history.isEmpty && $0.memories.isEmpty && $0.prompt == request.prompt && $0.effort == .low
                && !$0.agent && $0.context == nil
        })
        #expect(f.groq.requests.last?.research?.role == .synthesis)
    }

    @Test func appleSearchGetsEvidenceAndKeepsCloudDisconnected() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        let request = DotRequest(prompt: "Explain Swift", name: "Dot", provider: .apple,
                                 options: .init(tool: .wikipedia, keywords: "Swift language"),
                                 memories: ["personal"], history: pair)
        let response = try await DotRunner.run(request, assistant: f.store) { _ in }
        let sent = try #require(f.apple.requests.first)
        #expect(sent.research?.role == .report)
        #expect(sent.research?.results.first?.excerpt == "wiki-results")
        #expect(sent.history.isEmpty && sent.prompt == request.prompt)
        #expect(response.research?.sources.count == 1)
        #expect(f.groq.requests.isEmpty)
    }

    @Test func scheduledPromptsNeverIncludePrivateContextOrPreferences() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        try f.store.saveReplySettings(.init(instructions: "private instructions"), for: .apple, replacing: .init())
        let request = DotRequest(prompt: "Give me a writing exercise", name: "Dot", provider: .apple,
                                 memories: ["personal"], history: pair, scheduled: true)
        _ = try await DotRunner.run(request, assistant: f.store) { _ in }
        let sent = try #require(f.apple.requests.first)
        #expect(sent.history.isEmpty && sent.prompt == request.prompt)
        #expect(sent.context == nil && sent.memories.isEmpty)
        #expect(f.groq.requests.isEmpty)
    }

    @Test func excerptIsForOneExplicitChatOnly() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        try await f.connect()
        var request = DotRequest(prompt: "Summarize", name: "Dot", provider: .groq, history: pair, attachment: page)
        _ = try await DotRunner.run(request, assistant: f.store) { _ in }
        #expect(f.groq.requests.first?.context?.text == page.text)
        #expect(f.groq.requests.first?.history.isEmpty == true)
        request.scheduled = true
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        request.scheduled = false
        request.options = .init(tool: .web)
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        request.options = .init()
        f.store.setPageVisibility(false, for: "example.org")
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        #expect(f.groq.requests.count == 1)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func localCalculatorWorksWithoutAvailableModel() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        f.apple.availability = .unavailable("Offline")
        let request = DotRequest(prompt: "(48 + 12) × 15%", name: "Dot", provider: .apple, options: .init(tool: .calculator))
        let answer = try await DotRunner.run(request, assistant: f.store) { _ in }
        #expect(answer.text == "9")
        #expect(answer.research?.tool == .calculator)
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func refusesSensitiveInputsAndStaleProvidersBeforeCalls() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        let privateRequest = DotRequest(prompt: "api_key = private", name: "Dot", provider: .apple,
                                        options: .init(tool: .web))
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(privateRequest, assistant: f.store) { _ in } }
        try await f.connect()
        let stale = DotRequest(prompt: "local question", name: "Dot", provider: .apple, options: .init(tool: .web))
        await #expect(throws: CancellationError.self) { _ = try await DotRunner.run(stale, assistant: f.store) { _ in } }
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func cancellationSuppressesLateSnapshotsAndNeverFallsBack() async throws {
        let f = try WorkspaceFixture(); defer { f.clean() }
        try await f.connect()
        f.groq.time = .seconds(3)
        let request = DotRequest(prompt: "Explain Swift", name: "Dot", provider: .groq)
        var snapshots = [String]()
        let task = Task { @MainActor in
            try await DotRunner.run(request, assistant: f.store) { event in
                if case .snapshot(let text) = event { snapshots.append(text) }
            }
        }
        try await f.wait { !snapshots.isEmpty }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(snapshots == ["Partial"])
        #expect(f.apple.requests.isEmpty && f.overlap.cancelled == 1)
    }
}
