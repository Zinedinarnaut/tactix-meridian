import Foundation
import Testing
@testable import Atlas

@Suite("Browser profile persistence and isolation", .serialized)
@MainActor struct BrowserProfileTests {
    @Test("Browser process upgrade restores both profile sessions without merging private tabs")
    func browserProcessUpgrade() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-upgrade-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeyStore()
        let master = EncryptedVault(directory: root, keyStore: keys)
        let registry = BrowserProfileStore(vault: master)
        let work = try registry.create(name: "Work", icon: "briefcase", accent: .blue)
        let personal = LibraryStore(directory: root, vault: master)
        let scoped = master.scopedProfile(work.id)
        let named = LibraryStore(directory: scoped.directory, vault: scoped)
        let first = BrowserStore(library: personal)
        let second = BrowserStore(library: personal)
        let other = BrowserStore(profileIdentifier: work.engineIdentifier, library: named)
        let ephemeral = BrowserStore(isPrivate: true, library: personal)
        let pin = first.newTab(url: "https://example.test/a#anchor")
        first.togglePin(pin)
        let selected = second.newTab(url: "https://example.test/b?q=1")
        let task = other.newTab(url: "https://example.test/work")
        let secret = ephemeral.newTab(url: "https://example.test/private")
        personal.toggleBookmark(title: "Saved", url: pin.url)
        named.record(title: "Work", url: task.url)
        let ids = (first.tabs + second.tabs).map(\.id)
        let workIDs = other.tabs.map(\.id)
        for library in [personal, named] { BrowserStore.prepareSessionsForQuit(in: library) }
        for window in [second, other, ephemeral, first] { window.closeWindow() }
        let encrypted = try master.recordURL(for: "browser-session")
        let before = try Data(contentsOf: encrypted)
        let reopened = EncryptedVault(directory: root, keyStore: keys)
        let profiles = BrowserProfileStore(vault: reopened)
        #expect(profiles.profiles.map(\.id) == [BrowserProfile.legacyID, work.id])
        let fresh = LibraryStore(directory: root, vault: reopened)
        let freshWork = reopened.scopedProfile(work.id)
        let personalWindow = BrowserStore(library: fresh)
        let workWindow = BrowserStore(profileIdentifier: work.id.uuidString,
            library: LibraryStore(directory: freshWork.directory, vault: freshWork))
        defer { personalWindow.closeWindow(); workWindow.closeWindow() }
        #expect(personalWindow.tabs.map(\.id) == ids)
        #expect(personalWindow.selection == selected.id)
        #expect(personalWindow.tabs.first?.url == pin.url && personalWindow.tabs.first?.isPinned == true)
        #expect(!personalWindow.tabs.contains(where: { $0.id == secret.id }))
        #expect(personalWindow.library.bookmarks.first?.url == pin.url)
        #expect(workWindow.tabs.map(\.id) == workIDs && workWindow.selection == task.id)
        #expect(workWindow.library.history.first?.url == task.url)
        #expect(workWindow.engine(for: workWindow.selectedTab).profileIdentifier == work.engineIdentifier)
        #expect(try Data(contentsOf: encrypted) == before)
        #expect(keys.creationCount == 1)
    }

    @Test func profileDefaultsIdentityAndLiveObservationSurviveMetadataChanges() {
        let id = UUID(), otherID = UUID()
        let profile = BrowserProfile(id: id, name: "Fixture", icon: "briefcase", accent: .blue)
        var renamed = profile; renamed.name = "Renamed"; renamed.accent = .mint
        let browserDefaults = profile.defaults, settingsDefaults = renamed.defaults
        let other = BrowserProfile(id: otherID, name: "Other", icon: "house", accent: .rose).defaults
        defer {
            browserDefaults.removePersistentDomain(forName: "com.ziz.atlas.profile." + id.uuidString.lowercased())
            other.removePersistentDomain(forName: "com.ziz.atlas.profile." + otherID.uuidString.lowercased())
        }
        #expect(browserDefaults === settingsDefaults)
        #expect(browserDefaults !== other)
        #expect(BrowserProfile.legacy.defaults === UserDefaults.standard)
        let browserObserver = ProfileDefaultsObserver(), otherObserver = ProfileDefaultsObserver()
        browserDefaults.addObserver(browserObserver, forKeyPath: "appearance", options: [.new], context: nil)
        other.addObserver(otherObserver, forKeyPath: "appearance", options: [.new], context: nil)
        defer {
            browserDefaults.removeObserver(browserObserver, forKeyPath: "appearance")
            other.removeObserver(otherObserver, forKeyPath: "appearance")
        }
        settingsDefaults.set("dark", forKey: "appearance")
        #expect(browserObserver.values == ["dark"])
        #expect(otherObserver.values.isEmpty)
    }
    @Test func profilesPersistWithoutMovingLegacyDataOrSelectingOnCreate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-profile-registry-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: root, keyStore: keys)
        try vault.write(["legacy saved site"], key: "existing")
        let original = try Data(contentsOf: vault.recordURL(for: "existing"))
        let registry = BrowserProfileStore(vault: vault)
        let work = try registry.create(name: " Work ", icon: "briefcase", accent: .blue)
        #expect(registry.selectedProfileID == BrowserProfile.legacyID)
        #expect(work.name == "Work" && !work.engineIdentifier.isEmpty)
        try registry.select(work.id)
        try registry.update(id: work.id, name: "Research", icon: "graduationcap", accent: .purple)
        let restored = BrowserProfileStore(vault: EncryptedVault(directory: root, keyStore: keys))
        #expect(restored.isLoaded && restored.profiles.count == 2)
        #expect(restored.selectedProfile.name == "Research" && restored.selectedProfileID == work.id)
        #expect(try Data(contentsOf: vault.recordURL(for: "existing")) == original)
        #expect(BrowserProfile.legacy.engineIdentifier.isEmpty && BrowserProfile.legacy.defaults == .standard)
        #expect(keys.creationCount == 1)
    }
    @Test func registryFailureNeverReplacesCiphertextOrAllowsEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-profile-registry-failure-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeyStore(), vault = EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore())
        _ = BrowserProfileStore(vault: vault)
        let url = try vault.recordURL(for: "browser-profile-registry-v1")
        let before = try Data(contentsOf: url)
        let failed = BrowserProfileStore(vault: EncryptedVault(directory: root, keyStore: keys))
        #expect(!failed.isLoaded)
        #expect(throws: (any Error).self) { try failed.create(name: "Never saved") }
        #expect(try Data(contentsOf: url) == before)
        let lockedKeys = MemoryVaultKeyStore(locked: true)
        let locked = BrowserProfileStore(vault: EncryptedVault(directory: root, keyStore: lockedKeys))
        #expect(!locked.isLoaded && locked.errorMessage != nil && lockedKeys.creationCount == 0)
        #expect(throws: (any Error).self) { try locked.select(BrowserProfile.legacyID) }
    }
    @Test func scopedRecordsSeparateIdentityAndRejectCopiedCiphertext() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-profile-cipher-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeyStore(), master = EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore())
        try master.write(["original"], key: "same")
        let aID = UUID(), bID = UUID()
        let a = master.scopedProfile(aID), b = master.scopedProfile(bID)
        try a.write(["profile A"], key: "same"); try b.write(["profile B"], key: "same")
        #expect(try master.read([String].self, key: "same") == ["original"])
        #expect(try a.read([String].self, key: "same") == ["profile A"])
        #expect(try b.read([String].self, key: "same") == ["profile B"])
        let copied = try Data(contentsOf: a.recordURL(for: "same"))
        try copied.write(to: b.recordURL(for: "same"))
        #expect(throws: VaultError.corruptRecord) { try b.read([String].self, key: "same") }
        #expect(throws: VaultError.corruptRecord) { try b.write(["replacement"], key: "same") }
        #expect(try Data(contentsOf: b.recordURL(for: "same")) == copied)
        #expect(keys.creationCount == 0)
    }
    @Test func invalidProfileDetailsDoNotChangeTheRegistry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-profile-validation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = BrowserProfileStore(vault: EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore()))
        for name in ["", "\n", "bad\u{0}name", String(repeating: "a", count: 41)] {
            #expect(throws: (any Error).self) { try registry.create(name: name) }
        }
        #expect(throws: (any Error).self) { try registry.create(name: "Good", icon: "../bad") }
        #expect(registry.profiles == [.legacy])
    }
}

private final class ProfileDefaultsObserver: NSObject {
    private(set) var values: [String] = []
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if let value = change?[.newKey] as? String { values.append(value) }
    }
}
