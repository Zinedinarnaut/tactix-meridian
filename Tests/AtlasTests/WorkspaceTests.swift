import Foundation
import Testing
@testable import Atlas

@MainActor final class WorkspaceFixture {
    private let suite = "workspace-\(UUID().uuidString)"
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults: UserDefaults
    let vault: EncryptedVault
    let store: AssistantStore
    let apple: WorkspaceTestModel, groq: WorkspaceTestModel
    let overlap = WorkspaceOverlap()
    let search = WorkspaceFixtureSearch()
    let source = ResearchSource(title: "Example", url: URL(string: "https://example.org/research")!)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        vault = EncryptedVault(directory: temp, keyStore: MemoryVaultKeyStore())
        apple = WorkspaceTestModel("local-answer", overlap)
        groq = WorkspaceTestModel("cloud-answer", overlap)
        store = AssistantStore(defaults: defaults, vault: vault, appleClient: apple, groqClient: groq, searchClient: search)
    }

    func connect() async throws {
        try await store.connectGroq("gsk_" + UUID().uuidString) { _ in }
    }

    func clean() {
        #if ATLAS_RUST_DOT
        vault.dotArchive.flush()
        #endif
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: temp)
    }

    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }
}

actor WorkspaceFixtureSearch: AtlasSearchProviding {
    var requests: [String] = []
    var extracts: [String] = []
    var slowReads = false
    func slow() { slowReads = true }

    func search(tool: AtlasResearchTool, query: String) async throws -> [AtlasSearchHit] {
        requests.append("\(tool.rawValue):" + query)
        if query == "empty" { return [] }
        if query == "wait" { try await Task.sleep(for: .seconds(5)) }
        switch tool {
        case .web:
            if query == "partial" { throw AssistantError.incompleteStream }
            try await Task.sleep(for: .milliseconds(12))
            return [
                AtlasSearchHit(title: "Site", url: URL(string: "https://swift.org/"), excerpt: "web-results")!,
                AtlasSearchHit(title: "Swift", url: URL(string: "https://swift.org?utm_source=x#more"), excerpt: "duplicate")!,
                AtlasSearchHit(title: "Same repo", url: URL(string: "https://github.com/swiftlang/swift/"), excerpt: "duplicate")!,
                AtlasSearchHit(title: "Extra", url: URL(string: "https://example.org/swift"), excerpt: "extra")!
            ]
        case .github:
            if query == "swiftlang/swift" {
                if slowReads { try await Task.sleep(for: .milliseconds(130)) }
                return [AtlasSearchHit(title: "swiftlang/swift · README",
                    url: URL(string: "https://github.com/swiftlang/swift#readme"), excerpt: "README evidence")!]
            }
            return [AtlasSearchHit(title: "swiftlang/swift", url: URL(string: "https://github.com/swiftlang/swift"), excerpt: "repo-results")!]
        case .wikipedia:
            return [AtlasSearchHit(title: "Swift language", url: URL(string: "https://en.wikipedia.org/wiki/Swift_language"), excerpt: "wiki-results")!]
        default: throw AssistantError.incompleteStream
        }
    }

    func articleExtract(title: String) async throws -> String {
        extracts.append(title)
        return "article evidence"
    }
}

@MainActor final class WorkspaceOverlap {
    var count = 0, peak = 0, cancelled = 0
}

@MainActor final class WorkspaceTestModel: AppleAssistantResponding {
    var availability: AssistantProviderAvailability = .available
    let text: String
    let overlap: WorkspaceOverlap
    var time: Duration = .milliseconds(24)
    var fail = false
    var requests: [AppleAssistantRequest] = []
    init(_ text: String, _ overlap: WorkspaceOverlap) {
        self.text = text
        self.overlap = overlap
    }

    func respond(request: AppleAssistantRequest, toolHandler: (@MainActor (String, String) async throws -> String)?,
                 onSnapshot: @MainActor (String) -> Void, onContextNote: @escaping @MainActor (String) -> Void) async throws {
        try request.validate?()
        #expect(toolHandler == nil)
        requests.append(request)
        if let report = request.research, report.role == .report {
            request.presentEvidence(from: try report.content(question: request.prompt))
        }
        overlap.count += 1
        overlap.peak = max(overlap.peak, overlap.count)
        defer { overlap.count -= 1 }
        onSnapshot("Partial")
        do { try await Task.sleep(for: time) }
        catch {
            overlap.cancelled += 1
            onSnapshot("late response must be ignored")
            throw error
        }
        if fail { throw AssistantError.api("Request failed") }
        try request.validate?()
        onSnapshot(text + (request.research == nil ? "" : " [1]"))
    }
}

@MainActor @Suite("Atlas Workspace")
struct WorkspaceTests {
    @Test func lateREADMEPassageReachesTheModelWithoutSendingTheQuestionToGitHub() throws {
        let setup = String(repeating: "Read our installation notes and choose your local port.\n", count: 80)
        let readme = "# Intro\nA programming toolkit for everyday use.\n## Setup\n" + setup
            + "\n~~~\nDeep research counterfeit sample code\n~~~\n## Features\n- **Deep research** reads and ranks articles before synthesis."
        let hit = try #require(try AtlasSearchService.parse(tool: .github, query: "owner/project", data: Data(readme.utf8)).first)
        #expect(!hit.excerpt.contains("ranks articles"))
        let request = ResearchInput(role: .report, results: [hit])
        let text = try request.content(question: "How does deep research work?", limit: 415)
        #expect(text.contains("ranks articles") && !text.contains("counterfeit"))
        let normal = try ResearchInput(role: .search, results: [hit]).content(question: "How does deep research work?")
        #expect(normal.contains("installation notes"))
    }
    @Test func discoveryInterleavesAndDeduplicatesInStableOrder() async throws {
        let search = WorkspaceFixtureSearch()
        let result = try await WorkspaceDiscovery.find(query: "Swift", scope: .broad, using: search)
        #expect(result.sources.map(\.tool) == [.web, .github, .wikipedia, .web])
        #expect(result.sources.map(\.hit.excerpt) == ["web-results", "repo-results", "wiki-results", "extra"])
        #expect(result.unavailable.isEmpty)
        let partial = try await WorkspaceDiscovery.find(query: "partial", scope: .overview, using: search)
        #expect(partial.sources.map(\.tool) == [.wikipedia])
        #expect(partial.unavailable == ["DuckDuckGo"])
    }

    @Test func selectedSourcesOnlyWithSeparateQueryAndExplicitSave() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        f.store.messages = [.init(role: .user, content: "private chat canary")]
        f.store.draft = "old draft"
        let model = f.store.makeWorkspace()
        model.research.question = "Explain this language to a beginner."
        model.research.scope = .broad
        model.research.separateTerms = true
        model.research.keywords = "Swift"
        model.findSources()
        try await f.wait { !model.busy }
        #expect(await f.search.requests.sorted() == ["github:Swift", "web:Swift", "wikipedia:Swift"])
        #expect(f.groq.requests.isEmpty && f.apple.requests.isEmpty)
        #expect(model.research.chosen.count == 4)
        for source in model.research.chosen where source.tool == .web { model.research.toggle(source.id) }
        model.writeReport()
        try await f.wait { !model.busy }
        let request = try #require(f.groq.requests.first)
        #expect(request.prompt == model.research.question)
        #expect(request.research?.role == .report)
        #expect(request.history.isEmpty && request.context == nil && request.memories.isEmpty && !request.agent)
        let payload = try GroqChatPayload(request)
        let evidence = try #require(payload.messages.last?.content)
        #expect(evidence.contains("README evidence") && evidence.contains("article evidence"))
        #expect(evidence.hasSuffix(model.research.evidence))
        #expect(model.research.evidence.hasPrefix("[1]") && !model.research.evidence.contains(request.prompt))
        #expect(!evidence.contains("web-results") && !evidence.contains("private chat canary"))
        #expect(f.groq.requests.count == 1 && f.apple.requests.isEmpty)
        #expect(await f.search.extracts == ["Swift language"])
        #expect(model.research.reportSources.allSatisfy { $0.extended })
        #expect(model.research.report?.sources.map(\.url) == model.research.chosen.map(\.id))
        #expect(model.library.items.isEmpty && model.unsavedResults)
        model.saveReport()
        model.saveReport()
        #expect(model.library.items.count == 1 && !model.unsavedResults)
        #expect(model.library.items.first?.markdown.contains("https://github.com/swiftlang/swift") == true)
        let saved = try JSONEncoder().encode(model.library.items)
        #expect(saved.range(of: Data("article evidence".utf8)) == nil)
        #expect(f.store.draft == "old draft" && f.store.messages.count == 1)
    }

    @Test func localReportRequiresCurrentDiscoveryAndNeverFallsBackToCloud() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let model = f.store.makeWorkspace()
        model.research.question = "Swift"
        model.research.scope = .wiki
        model.findSources()
        try await f.wait { !model.busy }
        model.research.question = "unrelated"
        #expect(!model.research.current && model.research.chosen.isEmpty)
        model.writeReport()
        try await f.wait { !model.busy }
        #expect(f.apple.requests.isEmpty)
        model.research.question = "Swift"
        model.writeReport()
        try await f.wait { !model.busy }
        #expect(f.apple.requests.first?.research?.results.first?.excerpt == "article evidence")
        #expect(f.groq.requests.isEmpty)
        #expect(model.research.report?.body == "local-answer [1]")
        #expect(model.research.evidence.contains("article evidence"))
    }

    @Test func reservedDestinationsUnsafeQueriesAndExtraResultsCannotLeak() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let model = f.store.makeWorkspace()
        model.research.question = "user@example.com"
        model.findSources()
        try await f.wait { !model.busy }
        #expect(await f.search.requests.isEmpty)
        model.research.question = "private query"
        model.research.separateTerms = true
        model.findSources()
        try await f.wait { !model.busy }
        #expect(await f.search.requests.isEmpty)
        var forged: [WorkspaceSource] = []
        for tool in [AtlasResearchTool.github, .wikipedia, .web] {
            forged.append(.init(tool: tool, hit: AtlasSearchHit(title: "swiftlang/swift",
                url: URL(string: "https://example.org/swiftlang/swift"), excerpt: "untrusted")!))
        }
        let expanded = try await WorkspaceDiscovery.expand(forged, using: f.search)
        #expect(expanded == forged)
        #expect(await f.search.requests.isEmpty)
        #expect(await f.search.extracts.isEmpty)
        #expect(throws: AssistantError.self) { try AtlasSearchService.articleRequest(title: "A|B") }
        let request = try AtlasSearchService.articleRequest(title: "C++")
        #expect(request.url?.host == "en.wikipedia.org")
        #expect(request.url?.absoluteString.contains("titles=C%2B%2B") == true)
        #expect(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Authorization") == nil)
        let source = try #require(forged.first?.hit)
        let payload = ResearchInput(role: .report, results: Array(repeating: source, count: 5))
        let content = try payload.content(question: String(repeating: "é", count: 450), limit: 1_800)
        #expect(content.contains("[5]") && content.utf8.count <= 1_800)
        #expect(throws: AssistantError.self) { try payload.content(question: "test", limit: 400) }
    }

    @Test func providerChangedDuringLookupBlocksCloudAndCancellationDropsLateResults() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        let model = f.store.makeWorkspace()
        model.research.question = "Swift"
        model.research.scope = .github
        model.findSources()
        try await f.wait { !model.busy }
        await f.search.slow()
        model.writeReport()
        for _ in 0..<100 {
            if await f.search.requests.count == 2 { break }
            try await Task.sleep(for: .milliseconds(3))
        }
        let second = AssistantStore(defaults: f.defaults, vault: f.vault)
        second.selectProvider(.apple)
        try await f.wait { !model.busy }
        #expect(model.research.report == nil && f.groq.requests.isEmpty && f.apple.requests.isEmpty)
        #expect(model.problem != nil)
        f.store.reloadConfiguration()
        model.research.question = "wait"
        model.findSources()
        model.cancel()
        #expect(!model.busy && !model.research.current)
    }

    @Test func blindComparisonOverlapsAndBlendsOnlyLocally() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        let model = f.store.makeWorkspace()
        model.comparison.question = "Explain caching"
        model.compare()
        model.compare()
        try await f.wait { !model.busy }
        #expect(f.overlap.peak == 2)
        #expect(model.comparison.answers.map(\.id) == ["A", "B"])
        #expect(Set(model.comparison.answers.map(\.provider)) == [.apple, .groq])
        #expect(model.comparison.answers.allSatisfy(\.complete) && !model.comparison.revealed)
        let requests = f.apple.requests + f.groq.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.prompt == "Explain caching" && $0.history.isEmpty && $0.context == nil && $0.memories.isEmpty && !$0.agent })
        model.combine()
        #expect(!model.busy)
        model.reveal(.a)
        model.reveal(.b)
        #expect(model.comparison.vote == .a && model.comparison.revealed)
        model.combine()
        try await f.wait { !model.busy }
        let synthesis = try #require(f.apple.requests.last?.context?.text)
        #expect(f.groq.requests.count == 1 && f.apple.requests.count == 2)
        #expect(synthesis.contains("local-answer") && synthesis.contains("cloud-answer"))
        model.saveComparison()
        #expect(model.library.items.first?.kind == .comparison)
        #expect(model.library.items.first?.body.contains("Combined answer") == true)
        #expect(f.store.messages.isEmpty && f.store.conversations.isEmpty)
    }

    @Test func anIndividualFailureDoesNotDiscardTheOtherAnswer() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        f.groq.fail = true
        let model = f.store.makeWorkspace()
        model.comparison.question = "Explain caching"
        model.compare()
        try await f.wait { !model.busy }
        #expect(!model.comparison.canVote && model.comparison.hasAnswer)
        #expect(model.comparison.revealed)
        #expect(model.comparison.answers.first { $0.provider == .groq }?.text == "")
        #expect(model.comparison.answers.first { $0.provider == .apple }?.text == "local-answer")
        model.saveComparison()
        #expect(model.library.items.first?.body.contains("Partial") == false)
    }

    @Test func stoppingBothModelsSuppressesStaleCallbacks() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let model = f.store.makeWorkspace()
        model.comparison.question = "test"
        model.compare()
        try await f.wait { !model.busy }
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        try await f.connect()
        f.groq.time = .seconds(5)
        f.apple.time = .seconds(5)
        model.compare()
        try await f.wait { f.overlap.count == 2 }
        model.cancel()
        try await f.wait { f.overlap.cancelled == 2 }
        #expect(model.comparison.answers.isEmpty && !model.busy)
        model.comparison.question = "gsk_" + UUID().uuidString
        model.compare()
        try await f.wait { !model.busy }
        #expect(f.groq.requests.count == 1 && f.apple.requests.count == 1)
    }
}

@Suite("Workspace provider checks", .enabled(if: ProcessInfo.processInfo.environment["ATLAS_TEST_PUBLIC_SEARCH"] == "1"))
struct WorkspaceLiveTests {
    @Test func publicExtractAndProjectREADME() async throws {
        let service = AtlasSearchService()
        let extract = try await service.articleExtract(title: "Swift (programming language)")
        #expect(extract.count > 120 && extract.localizedStandardContains("Swift"))
        let found = try await WorkspaceDiscovery.find(query: "odysseus-dev/odysseus", scope: .github, using: service)
        #expect(found.sources.first?.extended == true)
        #expect(found.sources.first?.hit.excerpt.localizedStandardContains("odysseus") == true)
        let readme = try #require(found.sources.first?.hit)
        let focused = ResearchPassages.focus(readme, question: "How does Odysseus handle deep research and model comparisons?")
        #expect(!focused.isEmpty && focused.utf8.count <= 3_800)
    }
}
