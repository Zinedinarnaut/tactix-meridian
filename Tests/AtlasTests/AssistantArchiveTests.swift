import Foundation
import Testing
@testable import Atlas

@Suite("Assistant archives across profile windows", .serialized)
@MainActor struct AssistantArchiveTests {
    @Test func deletingAChatPreservesAnotherWindowsNewConversation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.cleanUp() }
        let first = fixture.store()
        await first.send(prompt: "First conversation")
        let firstID = try #require(first.conversations.first?.id)
        let second = fixture.store()
        await second.send(prompt: "Second conversation")
        first.deleteConversation(firstID)
        let saved = try #require(try fixture.vault.read([AssistantConversation].self, key: "assistant-conversations"))
        #expect(saved.map(\.title) == ["Second conversation"])
    }

    @Test func noteChangesMergeLatestNotesInsteadOfResurrectingDeletedOnes() throws {
        let fixture = try ArchiveFixture(); defer { fixture.cleanUp() }
        let first = fixture.store()
        first.configuration.browserMemoriesEnabled = true
        let second = fixture.store()
        first.remember(fixture.page("first"), note: "First note")
        second.remember(fixture.page("second"), note: "Second note")
        first.remember(fixture.page("third"), note: "Third note")
        var saved = try #require(try fixture.vault.read([BrowserMemory].self, key: "assistant-memories"))
        #expect(Set(saved.map(\.title)) == ["first", "second", "third"])
        let firstID = try #require(saved.first { $0.title == "first" }?.id)
        second.forgetMemory(firstID)
        first.setPageVisibility(false, for: "second.fixture.invalid")
        saved = try #require(try fixture.vault.read([BrowserMemory].self, key: "assistant-memories"))
        #expect(saved.map(\.title) == ["third"])
    }

    @Test func staleSettingsChangesKeepOtherWindowsPrivacyRules() throws {
        let fixture = try ArchiveFixture(); defer { fixture.cleanUp() }
        let first = fixture.store(), second = fixture.store()
        first.setPageVisibility(false, for: "private.fixture.invalid")
        second.configuration.browserMemoriesEnabled = true
        first.configuration.saveConversationHistory = false
        let saved = try #require(try fixture.vault.read(AssistantConfiguration.self, key: "assistant-configuration"))
        #expect(saved.disabledContextHosts == ["private.fixture.invalid"])
        #expect(saved.browserMemoriesEnabled && !saved.saveConversationHistory)
        #expect(!second.configuration.allowsPageContext(for: "https://private.fixture.invalid/"))
        second.setPageVisibility(false, for: "second.fixture.invalid")
        first.setPageVisibility(true, for: "private.fixture.invalid")
        let updated = try #require(try fixture.vault.read(AssistantConfiguration.self, key: "assistant-configuration"))
        #expect(updated.disabledContextHosts == ["second.fixture.invalid"])
    }

    @Test func closingAStaleWindowCannotRecreateClearedChats() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.cleanUp() }
        let first = fixture.store(), second = fixture.store()
        await second.send(prompt: "An earlier conversation")
        first.clearConversationHistory()
        second.cancel()
        #expect(try fixture.vault.read([AssistantConversation].self, key: "assistant-conversations") == nil)
        #expect(second.messages.isEmpty && second.conversations.isEmpty)
    }

    @Test func closingAStaleWindowHonorsDisabledConversationSaving() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.cleanUp() }
        let first = fixture.store(), second = fixture.store()
        await second.send(prompt: "An earlier conversation")
        first.configuration.saveConversationHistory = false
        second.cancel()
        #expect(try fixture.vault.read([AssistantConversation].self, key: "assistant-conversations") == nil)
        #expect(second.conversations.isEmpty)
    }
}

@MainActor private struct ArchiveFixture {
    let directory: URL
    let suite: String
    let defaults: UserDefaults
    let vault: EncryptedVault
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-archive-fixture-" + UUID().uuidString)
        suite = "atlas.archive.fixture." + UUID().uuidString
        defaults = try #require(UserDefaults(suiteName: suite))
        vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
    }
    func store() -> AssistantStore { AssistantStore(defaults: defaults, vault: vault, appleClient: ArchiveAppleFixture()) }
    func page(_ name: String) -> PageContext { .init(title: name, url: "https://\(name).fixture.invalid/", text: "Public synthetic text") }
    func cleanUp() { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
}

@MainActor private final class ArchiveAppleFixture: AppleAssistantResponding {
    var availability: AssistantProviderAvailability { .available }
    func respond(request: AppleAssistantRequest, toolHandler: (@MainActor (String, String) async throws -> String)?,
                 onSnapshot: @MainActor (String) -> Void, onContextNote: @escaping @MainActor (String) -> Void) async throws {
        try request.validate?()
        onSnapshot("Synthetic response")
    }
}
