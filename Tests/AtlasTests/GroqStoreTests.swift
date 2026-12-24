import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Groq profile and consent", .serialized) struct GroqStoreTests {
    @Test func keyIsCheckedBeforeSavingAndNeverCopiedIntoChatsOrDefaults() async throws {
        let fixture = try StoreFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        #expect(!store.groqConfigured && !store.usesGroq)
        try await fixture.connect(store)
        #expect(store.groqConfigured && store.usesGroq)
        await store.send(prompt: "hi")
        let reopened = fixture.store()
        #expect(reopened.groqConfigured && reopened.usesGroq)
        #expect(reopened.conversations.first?.provider == .groq)
        let record = try Data(contentsOf: fixture.vault.recordURL(for: "assistant-groq-credential"))
        #expect(record.range(of: Data(fixture.key.utf8)) == nil)
        let chats = try JSONEncoder().encode(reopened.conversations)
        #expect(chats.range(of: Data(fixture.key.utf8)) == nil)
        #expect(fixture.defaults.persistentDomain(forName: fixture.suite)?.isEmpty != false)
        let other = AssistantStore(defaults: fixture.defaults, vault: fixture.vault.scopedProfile(UUID()))
        #expect(!other.groqConfigured && !other.usesGroq)
        try reopened.disconnectGroq()
        #expect(!fixture.store().groqConfigured && !fixture.store().usesGroq)
        #expect(!FileManager.default.fileExists(atPath: try fixture.vault.recordURL(for: "assistant-groq-credential").path))
        #expect(fixture.store().conversations.count == 1)
    }

    @Test func failedAndCancelledReplacementKeepWorkingKey() async throws {
        let fixture = try StoreFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        try await fixture.connect(store)
        let first = store.groqCredentialID
        do {
            try await store.connectGroq(fixture.key + "replacement") { _ in throw AssistantError.api("Denied") }
            Issue.record("Should fail validation")
        } catch is AssistantError {}
        let task = Task {
            try await store.connectGroq(fixture.key + "other") { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.store().groqCredentialID == first)
    }

    @Test func onlyLastCompletedLiveCloudTurnCanFollowUp() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        store.configuration.browserMemoriesEnabled = true
        store.remember(f.page, note: "personal")
        await store.send(prompt: "local secret")
        try await f.connect(store)
        await store.send(prompt: "one")
        #expect(f.cloud.requests.first?.history.isEmpty == true)
        #expect(f.cloud.requests.first?.memories.isEmpty == true)
        #expect(store.conversations.first?.provider == nil)
        await store.send(prompt: "two")
        #expect(f.cloud.requests.last?.history.map(\.content) == ["one", "reply"])
        await store.send(prompt: "three")
        #expect(f.cloud.requests.last?.history.map(\.content) == ["two", "reply"])
        store.openConversation(try #require(store.conversations.first))
        await store.send(prompt: "reopened")
        #expect(f.cloud.requests.last?.history.isEmpty == true)
        await store.send(prompt: "selected", containsSelectedWriting: true)
        await store.send(prompt: "after selection")
        #expect(f.cloud.requests.last?.history.isEmpty == true)
        try await f.connect(store)
        await store.send(prompt: "new key")
        #expect(f.cloud.requests.last?.history.isEmpty == true)
        #expect(f.local.requests.count == 1)
    }

    @Test func imagesAndReactionsStayScopedToTheirOwnTurn() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        let jpeg = try DotVisual.prepare(.paste(DotVisualTests.photo())).jpeg
        await store.send(prompt: "What colour?", imageJPEG: jpeg)
        #expect(f.local.requests.isEmpty)
        try await f.connect(store)
        await store.send(prompt: "I just passed my exam!")
        #expect(store.messages.first?.dotReaction == .celebrate)
        await store.send(prompt: "What colour?", imageJPEG: jpeg, validateSource: { throw CancellationError() })
        #expect(f.cloud.requests.count == 1)
        await store.send(prompt: "What colour?", imageJPEG: jpeg)
        #expect(f.cloud.requests.last?.imageJPEG == jpeg)
        #expect(f.cloud.requests.last?.history.isEmpty == true)
        await store.send(prompt: "Next")
        #expect(f.cloud.requests.last?.history.isEmpty == true)
        #expect(f.cloud.requests.last?.imageJPEG == nil)
        #expect(f.cloud.requests.count == 3)
        let record = try JSONEncoder().encode(store.conversations)
        #expect(!String(decoding: record, as: UTF8.self).contains(jpeg.base64EncodedString()))
    }

    @Test func pageConsentIsRequiredAndNeverReplayed() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        store.configuration.browserMemoriesEnabled = true
        try await f.connect(store)
        await store.send(prompt: "no consent", context: f.page)
        #expect(f.cloud.requests.isEmpty)
        await store.send(prompt: "yes", context: f.page, sharePageWithGroq: true)
        #expect(f.cloud.requests.first?.context?.text == f.page.text)
        #expect(store.memories.isEmpty)
        await store.send(prompt: "next")
        #expect(f.cloud.requests.last?.context == nil && f.cloud.requests.last?.history.isEmpty == true)
        f.store().setPageVisibility(false, for: "fixture.invalid")
        await store.send(prompt: "blocked", context: f.page, sharePageWithGroq: true)
        #expect(f.cloud.requests.count == 2)
        #expect(store.error != nil)
        #expect(!String(decoding: try JSONEncoder().encode(store.conversations), as: UTF8.self).contains(f.page.text))
    }

    @Test func staleKeyProviderAndUnavailableModelFailClosed() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store(), settings = f.store()
        try await f.connect(settings)
        await store.send(prompt: "local draft", expectedProvider: .apple)
        #expect(f.cloud.requests.isEmpty && f.local.requests.isEmpty)
        try await f.connect(settings)
        await store.send(prompt: "previous key")
        #expect(f.cloud.requests.isEmpty)
        store.mode = .agent
        await store.send(prompt: "act")
        #expect(f.cloud.requests.isEmpty)
        store.mode = .chat
        f.cloud.fail = true
        await store.send(prompt: "no fallback")
        #expect(f.cloud.requests.count == 1 && f.local.requests.isEmpty)
        #expect(store.error == "Rate limited")
        try settings.disconnectGroq()
        await store.send(prompt: "stale")
        #expect(f.cloud.requests.count == 1 && f.local.requests.isEmpty)
        #expect(!store.groqConfigured && !store.usesGroq)
    }

    @Test func apiKeyMistakesNeverEnterAnArchiveOrRequest() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        await store.send(prompt: f.key)
        #expect(f.local.requests.isEmpty)
        try await f.connect(store)
        var page = f.page; page.text += f.key
        await store.send(prompt: "secret " + f.key)
        await store.send(prompt: "summarize", context: page, sharePageWithGroq: true)
        #expect(f.cloud.requests.isEmpty && store.messages.isEmpty && store.conversations.isEmpty)
    }

    @Test func replyPreferencesAreEncryptedProviderScopedAndKeptOutOfChatHistory() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        let local = AssistantReplySettings(length: .brief, style: .friendly, instructions: "LOCAL_STYLE_CANARY")
        let cloud = AssistantReplySettings(length: .detailed, style: .technical, instructions: "CLOUD_STYLE_CANARY")
        try store.saveReplySettings(local, for: .apple, replacing: .init())
        await store.send(prompt: "local question")
        #expect(f.local.requests.first?.prompt.contains(local.instructions) == true)
        try await f.connect(store)
        await store.send(prompt: "first cloud question")
        #expect(f.cloud.requests.first?.prompt == "first cloud question")
        try store.saveReplySettings(cloud, for: .groq, replacing: .init())
        let reopened = f.store()
        #expect(reopened.configuration.currentReplies == cloud)
        await reopened.send(prompt: "second cloud question")
        let request = try #require(f.cloud.requests.last)
        #expect(request.prompt.contains(cloud.instructions) && !request.prompt.contains(local.instructions))
        #expect(request.prompt.contains(cloud.style.instruction) && request.prompt.contains(cloud.length.instruction))
        #expect(request.prompt.hasSuffix("second cloud question"))
        await reopened.send(prompt: "follow up")
        #expect(f.cloud.requests.last?.history.map(\.content) == ["second cloud question", "reply"])
        let chats = try JSONEncoder().encode(reopened.conversations)
        let record = try Data(contentsOf: f.vault.recordURL(for: "assistant-configuration"))
        for setting in [cloud, local] {
            #expect(chats.range(of: Data(setting.instructions.utf8)) == nil)
            #expect(record.range(of: Data(setting.instructions.utf8)) == nil)
        }
        reopened.selectProvider(.apple)
        #expect(reopened.configuration.currentReplies == local)
    }

    @Test func replyPreferencesNeverReachSpecialistsOrBrowserAgents() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        let custom = AssistantReplySettings(style: .tutor, instructions: "CUSTOM_STYLE_CANARY")
        try store.saveReplySettings(custom, for: .apple, replacing: .init())
        store.mode = .agent
        store.browserToolHandler = { _, _ in "Synthetic reply" }
        await store.send(prompt: "help me research")
        #expect(f.local.requests.first?.prompt == "help me research")
        try await f.connect(store)
        try store.saveReplySettings(custom, for: .groq, replacing: .init())
        await store.send(prompt: "compare two options", research: .init(swarm: true))
        #expect(f.cloud.requests.count == 3)
        #expect(f.cloud.requests.allSatisfy { $0.prompt == "compare two options" })
    }

    @Test func customInstructionsRejectSecretsOversizeAndStaleWindowChanges() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let first = f.store(), other = f.store()
        let saved = AssistantReplySettings(length: .brief, style: .direct)
        try first.saveReplySettings(saved, for: .apple, replacing: .init())
        #expect(throws: AssistantError.self) { try other.saveReplySettings(.init(), for: .apple, replacing: .init()) }
        for bad in [f.key, String(repeating: "⚓️", count: 100)] {
            #expect(throws: AssistantError.self) {
                try first.saveReplySettings(.init(instructions: bad), for: .apple, replacing: saved)
            }
        }
        #expect(f.store().configuration.currentReplies == saved)
        #expect(try JSONDecoder().decode(AssistantConfiguration.self, from: Data("{}".utf8)).currentReplies == .init())
        try await f.connect(other)
        #expect(throws: AssistantError.self) { try first.saveReplySettings(.init(), for: .apple, replacing: saved) }
        #expect(f.store().configuration.currentReplies == .init())
    }

    @Test func replyDraftsSurviveNavigationWithoutLeavingTheirWindowOrProvider() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        try await f.connect(store)
        let draft = AssistantReplySettings(instructions: "PENDING_STYLE_CANARY")
        store.editReplies(draft, for: .groq)
        store.reloadConfiguration()
        #expect(store.replyDraft(for: .groq)?.edited == draft)
        #expect(f.store().replyDraft(for: .groq) == nil)
        await store.send(prompt: "Do not apply edits")
        #expect(f.cloud.requests.last?.prompt == "Do not apply edits")
        store.selectProvider(.apple)
        #expect(store.replyDraft(for: .groq) == nil && store.replyDraft(for: .apple) == nil)
        store.editReplies(.init(length: .brief), for: .apple)
        store.selectProvider(.groq)
        #expect(store.replyDraft(for: .groq)?.edited == draft)
        #expect(f.store().configuration.currentReplies == .init())
        try store.saveReplySettings(draft, for: .groq, replacing: .init())
        #expect(store.replyDraft(for: .groq) == nil && store.configuration.currentReplies == draft)
        store.selectProvider(.apple)
        #expect(store.replyDraft(for: .apple)?.edited.length == .brief)
        store.discardReplyDrafts(for: .apple)
        #expect(store.replyDraft(for: .apple) == nil)
    }

    @Test func privateEditsExpireOnKeyRotationAndPrivacyChanges() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let first = f.store()
        try await f.connect(first)
        let draft = AssistantReplySettings(instructions: "UNSAVED_STYLE")
        first.editReplies(draft, for: .groq)
        try await f.connect(f.store())
        #expect(throws: AssistantError.self) { try first.saveReplySettings(draft, for: .groq, replacing: .init()) }
        #expect(first.replyDraft(for: .groq) == nil)
        first.editReplies(draft, for: .groq)
        first.configuration.pageContextEnabled = false
        #expect(first.replyDraft(for: .groq) == nil)
        first.editReplies(draft, for: .groq)
        first.clearConversationHistory()
        #expect(first.replyDraft(for: .groq) == nil && f.store().configuration.currentReplies == .init())
    }

    @Test func pagePresetsKeepDraftAndRequireOneTimeConsent() async throws {
        let f = try StoreFixture(); defer { f.cleanUp() }
        let store = f.store()
        try await f.connect(store)
        store.draft = "UNSENT_DRAFT"
        let prompt = AssistantPageAction.checklist.prompt
        await store.send(prompt: prompt, context: f.page, preserveDraft: true)
        #expect(f.cloud.requests.isEmpty)
        await store.send(prompt: prompt, context: f.page, sharePageWithGroq: true, preserveDraft: true)
        #expect(f.cloud.requests.last?.prompt == prompt && f.cloud.requests.last?.context?.text == f.page.text)
        #expect(store.draft == "UNSENT_DRAFT")
        #expect(!String(decoding: try JSONEncoder().encode(store.conversations), as: UTF8.self).contains(store.draft))
        await store.send(prompt: "new question")
        #expect(f.cloud.requests.last?.history.isEmpty == true && f.cloud.requests.last?.context == nil)
    }
}

@MainActor private final class StoreFixture {
    let suite = "atlas-groq-\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults: UserDefaults
    let vault: EncryptedVault
    let cloud = RecordChat(), local = RecordChat()
    let key = "gsk_" + UUID().uuidString
    let page = PageContext(title: "Fixture", url: "https://fixture.invalid", text: "EXCERPT-CANARY")
    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
    }
    func store() -> AssistantStore {
        AssistantStore(defaults: defaults, vault: vault, appleClient: local, groqClient: cloud)
    }
    func connect(_ store: AssistantStore) async throws {
        try await store.connectGroq(key) { _ in }
    }
    func cleanUp() { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
}

@MainActor private final class RecordChat: AppleAssistantResponding {
    var requests: [AppleAssistantRequest] = []
    var availability: AssistantProviderAvailability { .available }
    var fail = false
    func respond(request: AppleAssistantRequest, toolHandler: (@MainActor (String, String) async throws -> String)?,
                 onSnapshot: @MainActor (String) -> Void, onContextNote: @escaping @MainActor (String) -> Void) async throws {
        try request.validate?()
        requests.append(request)
        if fail { throw AssistantError.api("Rate limited") }
        onSnapshot("reply")
    }
}
