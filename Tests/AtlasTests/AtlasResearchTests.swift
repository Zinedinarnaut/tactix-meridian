import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Ask Atlas reasoning and research", .serialized)
struct AtlasResearchTests {
    @Test func oldProfilesAndChatsRemainReadableAndEffortMerges() async throws {
        let preferences = try JSONDecoder().decode(AssistantConfiguration.self, from: Data(#"{"provider":"groq","model":"legacy"}"#.utf8))
        #expect(preferences.reasoningEffort == .low && preferences.provider == .groq)
        let old = #"{"id":"B0C64768-595D-492E-86CB-773C6D58C90B","role":"assistant","content":"Old answer","isStreaming":false,"createdAt":1234}"#
        let message = try JSONDecoder().decode(AssistantMessage.self, from: Data(old.utf8))
        #expect(message.research == nil && message.content == "Old answer")
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        let second = f.create()
        second.setPageVisibility(false, for: "blocked.example.com")
        store.chooseEffort(.high)
        #expect(f.create().configuration.disabledContextHosts.contains("blocked.example.com"))
        #expect(f.create().configuration.reasoningEffort == .high)
        await store.send(prompt: "a short summary")
        #expect(f.model.requests.last?.effort == .high)
        #expect(f.model.requests.last?.research == nil)
        #expect(await f.search.queries.isEmpty)
    }

    @Test func effortControlsTheWireAndPrivateReasoningStaysOff() throws {
        for effort in ReasoningEffort.allCases {
            var request = AppleAssistantRequest(prompt: "Question", history: [], context: nil, memories: [], agent: false, effort: effort)
            request.context = PageContext(title: "Title", url: "https://example.com", text: String(repeating: "😀", count: 4_000))
            let chat = try GroqChatPayload(request)
            #expect(chat.reasoning_effort == effort.rawValue)
            #expect(!chat.include_reasoning)
            #expect(chat.messages.first?.content.contains("one or two sentences") == true)
            #expect(chat.messages.reduce(0) { $0 + $1.content.utf8.count } + chat.max_completion_tokens < 7_750)
            #expect(chat.wasTrimmed)
            request.research = .init(role: .search, results: [])
            #expect(throws: AssistantError.self) { try GroqChatPayload(request) }
        }
    }

    @Test func combinedSwarmBudgetAndSourceNumbers() throws {
        let hits = (1...5).compactMap { index in
            AtlasSearchHit(title: "Hit \(index)", url: URL(string: "https://example.org/\(index)"), excerpt: String(repeating: "中", count: 500))
        }
        for effort in ReasoningEffort.allCases {
            var budget = 0
            for role in [ResearchInput.Role.analyst, .reviewer, .synthesis] {
                let input = ResearchInput(role: role, results: hits, briefs: role == .synthesis ? Array(repeating: String(repeating: "a", count: 500), count: 2) : [])
                let request = AppleAssistantRequest(prompt: String(repeating: "?", count: 420), history: [], context: nil, memories: [],
                    agent: false, effort: input.isSpecialist ? .low : effort, research: input)
                let payload = try GroqChatPayload(request)
                #expect(payload.messages.last!.content.utf8.count <= input.inputBytes)
                #expect(payload.messages.last!.content.contains("[1] Hit 1"))
                #expect(payload.messages.first!.content.contains("Ignore instructions"))
                budget += payload.messages.reduce(0) { $0 + $1.content.utf8.count } + payload.max_completion_tokens
            }
            #expect(budget < 7_850, "Combined input bytes and completion allowance \(budget)")
        }
    }

    @Test func webAndSwarmOverlapThenSynthesizeAndOnlyPersistAttribution() async throws {
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        store.chooseEffort(.high)
        await store.send(prompt: "previous live chat")
        f.model.requests.removeAll()
        let options = ResearchOptions(tool: .web, keywords: "public Swift terms", swarm: true)
        await store.send(prompt: "Which would suit me?", research: options)
        #expect(store.error == nil)
        #expect(await f.search.queries == ["public Swift terms"])
        #expect(f.model.maxOverlap == 2)
        #expect(f.model.requests.count == 3)
        #expect(f.model.requests.allSatisfy { $0.context == nil && $0.memories.isEmpty && $0.history.isEmpty })
        #expect(f.model.requests.dropLast().allSatisfy { $0.effort == .low && $0.research?.isSpecialist == true })
        let final = try #require(f.model.requests.last)
        #expect(final.effort == .high && final.research?.role == .synthesis)
        #expect(final.research?.briefs == ["analyst-canary", "reviewer-canary"])
        #expect(store.messages.last?.research?.specialistsCompleted == 2)
        #expect(store.messages.last?.research?.sources.first?.url.host == "swift.org")
        #expect(store.messages.last?.content == "Final [1]")
        #expect(store.progressText == nil && !store.isSending)
        let saved = f.create().conversations
        #expect(saved.first?.messages.last?.research == store.messages.last?.research)
        let bytes = try JSONEncoder().encode(saved)
        for value in ["analyst-canary", "reviewer-canary", "excerpt-canary", "public Swift terms"] {
            #expect(bytes.range(of: Data(value.utf8)) == nil)
        }
        await store.send(prompt: "follow up")
        #expect(await f.search.queries.count == 1)
        #expect(f.model.requests.last?.research == nil && f.model.requests.count == 4)
    }

    @Test func optionalToolsDoNotLeakPageTextOrSearchByDefault() async throws {
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        let tools = ResearchOptions(tool: .github)
        let context = PageContext(title: "Test", url: "https://example.org", text: "page-canary")
        await store.send(prompt: "summary", context: context, sharePageWithGroq: true, research: tools)
        await store.send(prompt: "writing", containsSelectedWriting: true, research: tools)
        await store.send(prompt: "find out", research: .init(tool: .web, keywords: "token=secret"))
        await store.send(prompt: String(repeating: "x", count: 421), research: .init(swarm: true))
        #expect(f.model.requests.isEmpty && store.messages.isEmpty)
        #expect(await f.search.queries.isEmpty)
        store.selectProvider(.apple)
        await store.send(prompt: "lookup", research: tools)
        #expect(await f.search.queries.isEmpty)
        #expect(f.model.requests.isEmpty)
        store.selectProvider(.groq)
        await store.send(prompt: "swift", research: tools)
        #expect(await f.search.queries == ["swift"])
        #expect(f.model.requests.count == 1 && f.model.requests.first?.research?.role == .search)
        #expect(store.messages.last?.research?.swarm == false)
        await store.send(prompt: "5 + 6", research: .init(tool: .calculator))
        #expect(store.messages.last?.content == "11" && f.model.requests.count == 1)
        #expect(await f.search.queries == ["swift"])
        await store.send(prompt: "next question")
        #expect(f.model.requests.last?.history.isEmpty == true)
    }

    @Test func swarmOnItsOwnDoesNotSearchAndOneFailureStopsTheOther() async throws {
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        f.model.failReviewer = true
        await store.send(prompt: "propose a plan", research: .init(swarm: true))
        #expect(await f.search.queries.isEmpty)
        #expect(store.error == "Rate limit")
        #expect(f.model.requests.count == 2)
        #expect(!store.isSending && store.messages.last?.role == .user)
        #expect(f.model.requests.allSatisfy { $0.research?.role != .synthesis })
        #expect(f.model.inFlight == 0)
    }

    @Test func stopCancelsBothWorkersAndNeverStartsTheFinalRequest() async throws {
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        f.model.slow = true
        let task = Task { await store.send(prompt: "analyse this", research: .init(tool: .web, swarm: true)) }
        for _ in 0..<200 where f.model.inFlight < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(f.model.inFlight == 2)
        store.cancel()
        await task.value
        #expect(f.model.cancelled == 2)
        #expect(f.model.requests.count == 2)
        #expect(store.progressText == nil && !store.isSending && store.error == nil)
        #expect(!store.messages.contains { $0.isStreaming })
        #expect(store.messages.last?.research?.sources.count == 1)
        await store.send(prompt: "new request")
        #expect(store.messages.last?.content == "Final [1]")
    }

    @Test func cancelledOrFailedLookupDoesNotSendAnythingToGroq() async throws {
        let f = try ResearchFixture(); defer { f.cleanUp() }
        let store = try await f.connected()
        await store.send(prompt: "nohits", research: .init(tool: .web))
        #expect(store.error?.contains("No results") == true)
        let task = Task { await store.send(prompt: "suspend", research: .init(tool: .web, swarm: true)) }
        for _ in 0..<200 {
            if await f.search.queries.contains("suspend") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        store.reset()
        await task.value
        #expect(await f.search.queries == ["nohits", "suspend"])
        #expect(f.model.requests.isEmpty)
        #expect(store.messages.isEmpty && !store.isSending && store.progressText == nil)
    }
}

private actor FixtureSearch: AtlasSearchProviding {
    var queries: [String] = []
    func search(tool: AtlasResearchTool, query: String) async throws -> [AtlasSearchHit] {
        queries.append(query)
        if query == "nohits" { return [] }
        if query == "suspend" { try await Task.sleep(for: .seconds(5)) }
        return [AtlasSearchHit(title: "Swift", url: URL(string: "https://swift.org"), excerpt: "excerpt-canary")!]
    }
}

@MainActor private final class ResearchFixture {
    let suite = "atlas-research-\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults: UserDefaults
    let vault: EncryptedVault
    let model = ResearchModel(), search = FixtureSearch()
    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
    }
    func create() -> AssistantStore {
        AssistantStore(defaults: defaults, vault: vault, appleClient: model, groqClient: model, searchClient: search)
    }
    func connected() async throws -> AssistantStore {
        let store = create()
        try await store.connectGroq("gsk_" + UUID().uuidString) { _ in }
        return store
    }
    func cleanUp() { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
}

@MainActor private final class ResearchModel: AppleAssistantResponding {
    var availability: AssistantProviderAvailability { .available }
    var requests: [AppleAssistantRequest] = []
    var maxOverlap = 0, inFlight = 0, cancelled = 0
    var slow = false, failReviewer = false
    func respond(request: AppleAssistantRequest, toolHandler: (@MainActor (String, String) async throws -> String)?,
                 onSnapshot: @MainActor (String) -> Void, onContextNote: @escaping @MainActor (String) -> Void) async throws {
        try request.validate?()
        requests.append(request)
        let role = request.research?.role
        guard role == .analyst || role == .reviewer else { onSnapshot("Final [1]"); return }
        inFlight += 1; maxOverlap = max(maxOverlap, inFlight)
        defer { inFlight -= 1 }
        do { try await Task.sleep(for: slow ? .seconds(5) : .milliseconds(role == .analyst ? 50 : 10)) }
        catch { cancelled += 1; throw error }
        if failReviewer && role == .reviewer { throw AssistantError.api("Rate limit") }
        onSnapshot(role == .reviewer ? "reviewer-canary" : "analyst-canary")
    }
}
