import Foundation
import Testing
@testable import Atlas

@Suite("On-device assistant and encrypted archives", .serialized)
struct AppleAssistantTests {
    @Test func legacyPreferencesRetainPrivacyAndUseOnlyApple() throws {
        let data = Data(#"{"provider":"openAI","model":"legacy-model","pageContextEnabled":false,"browserMemoriesEnabled":true,"saveConversationHistory":false,"disabledContextHosts":["private.test"]}"#.utf8)
        let value = try JSONDecoder().decode(AssistantConfiguration.self, from: data)
        #expect(value.provider == .apple)
        #expect(!value.pageContextEnabled && value.browserMemoriesEnabled && !value.saveConversationHistory)
        #expect(value.disabledContextHosts == ["private.test"])
        let preserved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        #expect(preserved["model"] as? String == "legacy-model")
    }

    @Test func conservativeContextUsesBytesForEmojiAndCombiningMarks() throws {
        let huge = "a" + String(repeating: "\u{0301}", count: 100_000)
        let longRequest = AppleAssistantRequest(prompt: huge, history: [], context: nil, memories: [], agent: false)
        #expect(throws: AssistantError.self) { _ = try AppleAssistantPrompt.prepareConservative(longRequest) }
        let context = PageContext(title: "Unicode", url: "https://user:secret@fixture.test/", text: huge + String(repeating: "🙂", count: 2_000))
        let request = AppleAssistantRequest(prompt: "Summarize this page", history: [], context: context, memories: [], agent: false)
        let prepared = try AppleAssistantPrompt.prepareConservative(request)
        #expect(prepared.text.utf8.count <= 1_800)
        #expect(prepared.wasTrimmed)
        #expect(prepared.text.contains("USER REQUEST:\nSummarize this page"))
        #expect(!prepared.text.contains("secret"))
    }

    @Test func siteVisibilityNormalizesSubdomainsAndTrailingDots() {
        var configuration = AssistantConfiguration()
        configuration.disabledContextHosts.insert("private.test")
        #expect(!configuration.allowsPageContext(for: "https://MAIL.private.test./"))
        #expect(configuration.allowsPageContext(for: "https://notprivate.test/"))
        #expect(!configuration.allowsPageContext(for: "ftp://allowed.test/"))
        configuration.pageContextEnabled = false
        #expect(!configuration.allowsPageContext(for: "https://allowed.test/"))
    }

    @Test @MainActor func nativeSnapshotsReplaceTextAndArchivesAreEncrypted() async throws {
        let setup = try makeStore(client: LocalFixture(snapshots: ["A short", "A short local summary."]))
        defer { setup.cleanUp() }
        await setup.store.send(prompt: "Summarize", context: PageContext(title: "Fixture", url: "https://fixture.test/", text: "Reference text"))
        #expect(setup.store.messages.last?.content == "A short local summary.")
        #expect(setup.store.providerName == "Apple Intelligence")
        #expect(setup.store.error == nil)
        let encrypted = try Data(contentsOf: setup.vault.recordURL(for: "assistant-conversations"))
        #expect(encrypted.range(of: Data("A short local summary".utf8)) == nil)
        #expect(setup.defaults.data(forKey: "Atlas.assistant.conversations") == nil)
        #expect(try setup.vault.read([AssistantConversation].self, key: "assistant-conversations")?.count == 1)
    }

    @Test @MainActor func unavailableModelNeverCallsAnotherService() async throws {
        let fixture = LocalFixture(availability: .unavailable("Enable Apple Intelligence in System Settings."))
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        #expect(!setup.store.canSend)
        await setup.store.send(prompt: "Write a reply")
        #expect(setup.store.error == "Enable Apple Intelligence in System Settings.")
        #expect(fixture.requests.isEmpty)
    }

    @Test @MainActor func hiddenContextDoesNotEnterChatArchivesOrLaterTurns() async throws {
        let fixture = LocalFixture(snapshots: ["A summary"], trimNote: "Page excerpt only")
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        let context = PageContext(title: "Fixture", url: "https://fixture.test/", text: "RAW_PAGE_CANARY")
        await setup.store.send(prompt: "Summarize", context: context)
        setup.store.configuration.pageContextEnabled = false
        await setup.store.send(prompt: "Continue", context: context)
        #expect(fixture.requests.last?.context == nil)
        #expect(fixture.requests.last?.history.contains { $0.content.contains("RAW_PAGE_CANARY") } == false)
        #expect(setup.store.contextTrimNote == "Page excerpt only")
        let archive = try setup.vault.read([AssistantConversation].self, key: "assistant-conversations")
        #expect(archive?.flatMap(\.messages).contains { $0.content.contains("RAW_PAGE_CANARY") } == false)
    }

    @Test @MainActor func cancellationKeepsPartialLocalOutput() async throws {
        let fixture = LocalFixture(snapshots: ["Partial local text"], delay: .seconds(2))
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        // Wait for the first snapshot, even if other suites are occupying
        // the main actor. Cancelling before it arrives tests a different case.
        let (snapshots, signal) = AsyncStream<Void>.makeStream()
        fixture.didDeliverSnapshot = { signal.yield(()) }
        let task = Task { @MainActor in
            defer { signal.finish() }
            await setup.store.send(prompt: "Write")
        }
        var iterator = snapshots.makeAsyncIterator()
        let didStream = await iterator.next() != nil
        #expect(didStream && setup.store.isSending)
        #expect(setup.store.messages.last?.content == "Partial local text")
        setup.store.cancel()
        await task.value
        #expect(!setup.store.isSending)
        #expect(setup.store.messages.last?.content == "Partial local text")
        #expect(setup.store.error == nil)
    }

    @Test @MainActor func finalAnswerFollowsCompletedToolStatuses() async throws {
        let fixture = LocalFixture(snapshots: ["Read the page."], toolCalls: [("read_page", "{}")])
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        setup.store.mode = .agent
        setup.store.browserToolHandler = { _, _ in "Public reference text" }
        await setup.store.send(prompt: "Read this page")
        #expect(setup.store.messages.map(\.role) == [.user, .tool, .assistant])
        #expect(setup.store.messages[1].content == "Read current page")
        #expect(setup.store.messages.last?.content == "Read the page.")
    }

    @Test @MainActor func blockedNavigationNeverCallsTheBrowser() async throws {
        let fixture = LocalFixture(snapshots: [], toolCalls: [("navigate", #"{"url":"https://blocked.test./"}"#)])
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        setup.store.setPageVisibility(false, for: "blocked.test")
        setup.store.mode = .agent
        var called = false
        setup.store.browserToolHandler = { _, _ in called = true; return "" }
        await setup.store.send(prompt: "Read")
        #expect(!called)
        #expect(setup.store.error?.contains("disabled for page context") == true)
    }

    @Test @MainActor func repeatedReadEndsToolPhaseBeforeASecondBrowserAction() async throws {
        guard #available(macOS 26.0, *) else { return }
        var calls = 0
        let executor = AppleBrowserToolExecutor(handler: { _, _ in calls += 1; return "A verified page" }, onContextNote: { _ in }, tokenCounter: { _ in 5 })
        _ = try await executor.run(name: "read_page", arguments: "{}")
        do { _ = try await executor.run(name: "read_page", arguments: "{}"); Issue.record("Repeated read should end the tool phase") }
        catch is AppleToolPhaseComplete { #expect(calls == 1); #expect(executor.records.count == 1) }
    }

    @Test @MainActor func toolActionsAreCappedAndOutputIsExcerpted() async throws {
        guard #available(macOS 26.0, *) else { return }
        var calls = 0
        let executor = AppleBrowserToolExecutor(handler: { _, _ in calls += 1; return "OK" }, onContextNote: { _ in }, tokenCounter: { _ in 1 })
        for number in 0..<8 { _ = try await executor.run(name: "navigate", arguments: "\(number)") }
        do { _ = try await executor.run(name: "navigate", arguments: "ninth"); Issue.record("Ninth action should be rejected") }
        catch AssistantError.toolLimit { #expect(calls == 8) }
        var note: String?
        let excerpt = AppleBrowserToolExecutor(handler: { _, _ in String(repeating: "Reference ", count: 5_000) }, onContextNote: { note = $0 }, tokenCounter: { $0.count })
        let output = try await excerpt.run(name: "read_page", arguments: "{}")
        #expect(output.count < 800 && output.contains("excerpt"))
        #expect(note != nil)
    }

    @Test @MainActor func plaintextPreferencesChatsAndMemoriesMigrateOnlyToAuthenticatedFiles() throws {
        let setup = try makeStore(client: LocalFixture())
        defer { setup.cleanUp() }
        let archive = AssistantConversation(id: UUID(), title: "Saved chat", messages: [AssistantMessage(role: .user, content: "Preserve this conversation")], updatedAt: Date())
        let note = BrowserMemory(title: "Saved page", url: "https://saved.test/", note: "Preserve this note")
        var preferences = AssistantConfiguration(); preferences.disabledContextHosts = ["private.test"]
        setup.defaults.set(try JSONEncoder().encode([archive]), forKey: "Atlas.assistant.conversations")
        setup.defaults.set(try JSONEncoder().encode([note]), forKey: "Atlas.assistant.memories")
        setup.defaults.set(try JSONEncoder().encode(preferences), forKey: "Atlas.assistant.configuration")
        setup.store.reloadConfiguration()
        #expect(setup.store.storageAvailable)
        #expect(setup.store.conversations.first?.messages.first?.content == "Preserve this conversation")
        #expect(setup.store.memories.first?.note == "Preserve this note")
        for key in ["configuration", "conversations", "memories"] { #expect(setup.defaults.data(forKey: "Atlas.assistant." + key) == nil) }
        #expect(try setup.vault.read(AssistantConfiguration.self, key: "assistant-configuration")?.disabledContextHosts == ["private.test"])
    }

    @Test @MainActor func lockedMigrationPreservesLegacyAndDoesNotOverwriteWithEmptyData() async throws {
        let setup = try makeStore(client: LocalFixture())
        defer { setup.cleanUp() }
        let data = try JSONEncoder().encode([AssistantConversation(id: UUID(), title: "Old", messages: [], updatedAt: Date())])
        setup.defaults.set(data, forKey: "Atlas.assistant.conversations")
        let lockedKeys = MemoryVaultKeyStore(locked: true)
        let lockedVault = EncryptedVault(directory: setup.directory.appendingPathComponent("locked"), keyStore: lockedKeys)
        let store = AssistantStore(defaults: setup.defaults, vault: lockedVault, appleClient: LocalFixture())
        #expect(!store.storageAvailable && store.storageError != nil)
        await store.send(prompt: "A temporary local chat")
        store.clearConversationHistory()
        #expect(setup.defaults.data(forKey: "Atlas.assistant.conversations") == data)
        #expect(lockedKeys.creationCount == 0)
        #expect(!FileManager.default.fileExists(atPath: try lockedVault.recordURL(for: "assistant-conversations").path))
        lockedKeys.isLocked = false; store.reloadConfiguration()
        #expect(store.storageAvailable && store.conversations.first?.title == "Old")
    }

    @Test @MainActor func corruptArchiveRemainsAuthoritativeAndCannotBeClearedOrReplaced() async throws {
        let setup = try makeStore(client: LocalFixture())
        defer { setup.cleanUp() }
        await setup.store.send(prompt: "Preserve")
        let url = try setup.vault.recordURL(for: "assistant-conversations")
        var corrupt = try Data(contentsOf: url); corrupt[corrupt.count - 1] ^= 1; try corrupt.write(to: url)
        let freshVault = EncryptedVault(directory: setup.directory, keyStore: setup.keys)
        let fresh = AssistantStore(defaults: setup.defaults, vault: freshVault, appleClient: LocalFixture())
        #expect(!fresh.storageAvailable)
        await fresh.send(prompt: "Temporary")
        fresh.clearConversationHistory()
        #expect(try Data(contentsOf: url) == corrupt)
    }

    @Test @MainActor func anotherWindowsPrivacyChangesStopFurtherAgentWork() async throws {
        let fixture = LocalFixture(snapshots: ["Must not appear"], toolCalls: [("read_page", "{}")])
        let setup = try makeStore(client: fixture)
        defer { setup.cleanUp() }
        let settings = AssistantStore(defaults: setup.defaults, vault: setup.vault, appleClient: LocalFixture())
        setup.store.mode = .agent
        setup.store.browserToolHandler = { _, _ in settings.configuration.pageContextEnabled = false; return "Read text" }
        await setup.store.send(prompt: "Read")
        #expect(!setup.store.isSending)
        #expect(!setup.store.messages.contains { $0.content == "Must not appear" })
    }

    @Test @MainActor func clearingHistoryCannotBeUndoneByABackgroundAgent() async throws {
        let setup = try makeStore(client: LocalFixture(toolCalls: [("read_page", "{}")]))
        defer { setup.cleanUp() }
        let settings = AssistantStore(defaults: setup.defaults, vault: setup.vault, appleClient: LocalFixture())
        setup.store.mode = .agent
        setup.store.browserToolHandler = { _, _ in settings.clearConversationHistory(); return "Read text" }
        await setup.store.send(prompt: "Read")
        #expect(setup.store.messages.isEmpty && setup.store.conversations.isEmpty)
        #expect(try setup.vault.read([AssistantConversation].self, key: "assistant-conversations") == nil)
    }

    @MainActor private func makeStore(client: LocalFixture) throws -> LocalTestSetup {
        let suite = "AppleAssistantTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: directory, keyStore: keys)
        return LocalTestSetup(store: AssistantStore(defaults: defaults, vault: vault, appleClient: client), keys: keys, vault: vault, directory: directory, defaults: defaults, suite: suite)
    }
}

@MainActor private struct LocalTestSetup {
    var store: AssistantStore
    var keys: MemoryVaultKeyStore
    var vault: EncryptedVault
    var directory: URL
    var defaults: UserDefaults
    var suite: String
    func cleanUp() { store.cancel(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
}

@MainActor private final class LocalFixture: AppleAssistantResponding {
    var availability: AssistantProviderAvailability
    var requests: [AppleAssistantRequest] = []
    var snapshots: [String]
    var trimNote: String?
    var toolCalls: [(String, String)]
    var delay: Duration?
    var didDeliverSnapshot: (() -> Void)?
    init(availability: AssistantProviderAvailability = .available, snapshots: [String] = ["Local response"], trimNote: String? = nil, toolCalls: [(String, String)] = [], delay: Duration? = nil) {
        self.availability = availability; self.snapshots = snapshots; self.trimNote = trimNote; self.toolCalls = toolCalls; self.delay = delay
    }
    func respond(request: AppleAssistantRequest, toolHandler: (@MainActor (String, String) async throws -> String)?, onSnapshot: @MainActor (String) -> Void, onContextNote: @escaping @MainActor (String) -> Void) async throws {
        requests.append(request)
        try request.validate?()
        if let trimNote { onContextNote(trimNote) }
        for call in toolCalls { _ = try await toolHandler?(call.0, call.1) }
        for text in snapshots {
            try Task.checkCancellation()
            onSnapshot(text)
            didDeliverSnapshot?()
        }
        if let delay { try await Task.sleep(for: delay) }
        try request.validate?()
    }
}
