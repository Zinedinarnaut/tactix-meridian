import Foundation
import Testing
#if canImport(Atlas)
@testable import Atlas
#else
@testable import VaultHarness
#endif

@Suite("Authenticated encrypted storage", .serialized)
@MainActor
struct EncryptedVaultTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-vault-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func fixture() throws -> (URL, MemoryVaultKeyStore, EncryptedVault) {
        let directory = try temporaryDirectory()
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys))
    }

    @Test func roundTripUsesRandomNoncesAndNoPlaintextFiles() throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let value = ["private": "Local bookmark title 日本語 🙂", "note": "Only the encrypted record is persisted."]
        try vault.write(value, key: "example")
        let url = try vault.recordURL(for: "example")
        let first = try Data(contentsOf: url)
        #expect(!String(decoding: first, as: UTF8.self).contains(value["private"]!))
        #expect(try vault.read([String: String].self, key: "example") == value)
        try vault.write(value, key: "example")
        #expect(try Data(contentsOf: url) != first)
        let reopened = EncryptedVault(directory: vault.directory, keyStore: keys)
        #expect(try reopened.read([String: String].self, key: "example") == value)
        #expect(keys.creationCount == 1)
        let dirMode = try FileManager.default.attributesOfItem(atPath: vault.directory.path)[.posixPermissions] as? NSNumber
        let fileMode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(dirMode?.intValue == 0o700)
        #expect(fileMode?.intValue == 0o600)
    }

    @Test func wrongKeyNeverOverwritesAnExistingRecord() throws {
        let (directory, _, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["original"], key: "example")
        let url = try vault.recordURL(for: "example")
        let before = try Data(contentsOf: url)
        let wrongKeys = MemoryVaultKeyStore(key: Data(repeating: 42, count: 32))
        let wrongVault = EncryptedVault(directory: vault.directory, keyStore: wrongKeys)
        #expect(throws: VaultError.corruptRecord) { try wrongVault.read([String].self, key: "example") }
        #expect(throws: VaultError.corruptRecord) { try wrongVault.write(["replacement"], key: "example") }
        #expect(try Data(contentsOf: url) == before)
        #expect(wrongKeys.creationCount == 0)
    }

    @Test(arguments: ["tag", "header", "truncated"])
    func damagedRecordsNeverFallBackToPlaintextOrResetKeys(_ damage: String) throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["original"], key: "example")
        let url = try vault.recordURL(for: "example")
        var payload = try Data(contentsOf: url)
        if damage == "tag" { payload[payload.count - 1] ^= 1 }
        else if damage == "header" { payload[0] ^= 1 }
        else { payload = Data(payload.prefix(8)) }
        try payload.write(to: url)
        var consultedLegacy = false
        var removedLegacy = false
        let reopened = EncryptedVault(directory: vault.directory, keyStore: keys)
        #expect(throws: (any Error).self) {
            try reopened.readMigrating([String].self, key: "example", legacyData: {
                consultedLegacy = true
                return try JSONEncoder().encode(["legacy"])
            }, removeLegacy: { removedLegacy = true })
        }
        #expect(!consultedLegacy)
        #expect(!removedLegacy)
        #expect(throws: (any Error).self) { try reopened.write(["empty fallback"], key: "example") }
        #expect(throws: (any Error).self) { try reopened.remove(key: "example") }
        #expect(try Data(contentsOf: url) == payload)
        #expect(keys.creationCount == 1)
        #expect(reopened.state.message != nil)
    }

    @Test func recordNamesAreAuthenticated() throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["Bookmarks"], key: "bookmarks")
        try vault.write(["History"], key: "history")
        let source = try Data(contentsOf: vault.recordURL(for: "bookmarks"))
        let destination = try vault.recordURL(for: "history")
        try source.write(to: destination)
        let reopened = EncryptedVault(directory: vault.directory, keyStore: keys)
        #expect(throws: VaultError.corruptRecord) { try reopened.read([String].self, key: "history") }
        #expect(try Data(contentsOf: destination) == source)
    }

    @Test func migrationDeletesLegacyOnlyAfterEncryptedDiskReadBack() throws {
        let (directory, _, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let value = ["A migrated bookmark", "Another entry"]
        let legacyURL = directory.appendingPathComponent("legacy.json")
        let original = try JSONEncoder().encode(value)
        try original.write(to: legacyURL)
        var verifiedBeforeDelete = false
        let loaded = try vault.readMigrating([String].self, key: "bookmarks", legacyData: {
            try Data(contentsOf: legacyURL)
        }, removeLegacy: {
            verifiedBeforeDelete = try vault.read([String].self, key: "bookmarks") == value
            try FileManager.default.removeItem(at: legacyURL)
        })
        #expect(loaded == value)
        #expect(verifiedBeforeDelete)
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
        #expect(try vault.read([String].self, key: "bookmarks") == value)
    }

    @Test func migrationWriteFailureKeepsPlaintextAndOldCiphertext() throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["saved"], key: "already-saved")
        let savedURL = try vault.recordURL(for: "already-saved")
        let savedBytes = try Data(contentsOf: savedURL)
        let legacy = directory.appendingPathComponent("legacy.json")
        let old = try JSONEncoder().encode(["never discard this"])
        try old.write(to: legacy)
        let faulty = VaultFaultFiles()
        faulty.rejectWrites = true
        let failedVault = EncryptedVault(directory: vault.directory, keyStore: keys, files: faulty)
        #expect(throws: (any Error).self) { try failedVault.readMigrating([String].self, key: "migration", legacyURL: legacy) }
        #expect(try Data(contentsOf: legacy) == old)
        #expect(try Data(contentsOf: savedURL) == savedBytes)
        #expect(throws: (any Error).self) { try failedVault.write(["changed"], key: "already-saved") }
        #expect(try Data(contentsOf: savedURL) == savedBytes)
        #expect(try vault.read([String].self, key: "already-saved") == ["saved"])
    }

    @Test func failedReadBackPreservesBothLegacyAndDamagedEncryptedCopy() throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("legacy.json")
        let old = try JSONEncoder().encode(["legacy must survive"])
        try old.write(to: legacy)
        let faulty = VaultFaultFiles()
        faulty.corruptWrites = true
        let failedVault = EncryptedVault(directory: vault.directory, keyStore: keys, files: faulty)
        #expect(throws: VaultError.corruptRecord) { try failedVault.readMigrating([String].self, key: "migration", legacyURL: legacy) }
        #expect(try Data(contentsOf: legacy) == old)
        let ciphertext = try Data(contentsOf: vault.recordURL(for: "migration"))
        #expect(!ciphertext.isEmpty)
        #expect(keys.creationCount == 1)
        #expect(throws: VaultError.corruptRecord) { try failedVault.readMigrating([String].self, key: "migration", legacyURL: legacy) }
        #expect(try Data(contentsOf: vault.recordURL(for: "migration")) == ciphertext)
    }

    @Test func malformedLegacyIsPreservedWithoutCreatingAKey() throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("legacy.json")
        let bytes = Data("not valid JSON".utf8)
        try bytes.write(to: legacy)
        #expect(throws: VaultError.corruptRecord) { try vault.readMigrating([String].self, key: "migration", legacyURL: legacy) }
        #expect(try Data(contentsOf: legacy) == bytes)
        #expect(keys.creationCount == 0)
        #expect(!FileManager.default.fileExists(atPath: (try vault.recordURL(for: "migration")).path))
    }

    @Test func aDifferingLegacyRemainderIsAlsoPreservedEncrypted() throws {
        let (directory, _, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["current"], key: "bookmarks")
        let legacy = directory.appendingPathComponent("legacy.json")
        try JSONEncoder().encode(["older leftover"]).write(to: legacy)
        #expect(try vault.readMigrating([String].self, key: "bookmarks", legacyURL: legacy) == ["current"])
        #expect(try vault.read([String].self, key: "bookmarks-legacy-copy") == ["older leftover"])
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func lockedStateIsRecoverableWithoutReplacingDataOrKey() async throws {
        let (directory, keys, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["original"], key: "example")
        let url = try vault.recordURL(for: "example")
        let before = try Data(contentsOf: url)
        keys.isLocked = true
        let locked = EncryptedVault(directory: vault.directory, keyStore: keys)
        #expect(throws: VaultError.locked) { try locked.read([String].self, key: "example") }
        #expect(locked.state == .locked)
        #expect(throws: VaultError.locked) { try locked.write(["replacement"], key: "example") }
        keys.isLocked = false
        try await locked.unlock()
        #expect(locked.state == .ready)
        #expect(try locked.read([String].self, key: "example") == ["original"])
        #expect(try Data(contentsOf: url) == before)
        #expect(keys.creationCount == 1)
    }

    @Test func productionLikeKeysNeverRunSynchronouslyAndUnlockIsSharedAcrossWindows() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixtureKey = Data(repeating: 17, count: 32)
        let vaultDirectory = directory.appendingPathComponent("vault")
        let seed = EncryptedVault(directory: vaultDirectory, keyStore: MemoryVaultKeyStore(key: fixtureKey))
        try seed.write(["existing encrypted data"], key: "example")
        let originalURL = try seed.recordURL(for: "example")
        let originalBytes = try Data(contentsOf: originalURL)
        let provider = ExplicitUnlockTestKeys(key: fixtureKey)
        let vault = EncryptedVault(directory: vaultDirectory, keyStore: provider)
        #expect(throws: VaultError.locked) { try vault.read([String].self, key: "example") }
        #expect(throws: VaultError.locked) { try vault.write(["never write before unlock"], key: "other") }
        #expect(provider.synchronousCalls == 0)
        #expect(!provider.started)
        let initiatingWindow = Task { @MainActor in try await vault.unlock() }
        let deadline = Date().addingTimeInterval(2)
        while !provider.started && Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(provider.started)
        #expect(vault.isUnlocking)
        let anotherWindow = Task { @MainActor in try await vault.unlock() }
        await Task.yield()
        // Closing the first window cancels its task, not the shared OS authorization.
        initiatingWindow.cancel()
        provider.allowAccess()
        try await initiatingWindow.value
        try await anotherWindow.value
        #expect(provider.interactiveReads == 1)
        #expect(provider.synchronousCalls == 0)
        #expect(!provider.usedMainThread)
        #expect(!vault.isUnlocking)
        #expect(vault.state == .ready)
        #expect(try vault.read([String].self, key: "example") == ["existing encrypted data"])
        try vault.write(["new encrypted data"], key: "other")
        #expect(provider.synchronousCalls == 0)
        #expect(try Data(contentsOf: originalURL) == originalBytes)
    }

    @Test func creatingAProductionLikeKeyAlsoRunsOnlyInTheUnlockWorker() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ExplicitUnlockTestKeys()
        let vault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: provider)
        #expect(throws: VaultError.locked) { try vault.write(["must wait"], key: "example") }
        #expect(provider.synchronousCalls == 0)
        let unlock = Task { @MainActor in try await vault.unlock() }
        let deadline = Date().addingTimeInterval(2)
        while !provider.started && Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(vault.isUnlocking)
        provider.allowAccess()
        try await unlock.value
        #expect(provider.interactiveReads == 1)
        #expect(provider.interactiveCreations == 1)
        #expect(provider.synchronousCalls == 0)
        #expect(!provider.usedMainThread)
        try vault.write(["saved after authorization"], key: "example")
        #expect(try vault.read([String].self, key: "example") == ["saved after authorization"])
    }

    @Test func missingKeyWithExistingCiphertextNeverCreatesAReplacement() async throws {
        let (directory, _, vault) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.write(["irreplaceable"], key: "example")
        let url = try vault.recordURL(for: "example")
        let before = try Data(contentsOf: url)
        let emptyKeys = MemoryVaultKeyStore()
        let reopened = EncryptedVault(directory: vault.directory, keyStore: emptyKeys)
        #expect(throws: VaultError.missingKey) { try reopened.read([String].self, key: "example") }
        #expect(throws: VaultError.missingKey) { try reopened.write(["new"], key: "other") }
        do { try await reopened.unlock(); Issue.record("An old encrypted profile cannot get a replacement key") }
        catch { #expect(error as? VaultError == .missingKey) }
        #expect(emptyKeys.creationCount == 0)
        #expect(try Data(contentsOf: url) == before)
    }
}

private final class VaultFaultFiles: VaultFileAccess {
    let base = SecureVaultFiles()
    var rejectWrites = false
    var corruptWrites = false
    func exists(_ url: URL) -> Bool { base.exists(url) }
    func prepareDirectory(_ url: URL) throws { try base.prepareDirectory(url) }
    func read(_ url: URL) throws -> Data { try base.read(url) }
    func remove(_ url: URL) throws { try base.remove(url) }
    func hasEncryptedRecords(in directory: URL) throws -> Bool { try base.hasEncryptedRecords(in: directory) }
    func writeAtomically(_ data: Data, to url: URL) throws {
        if rejectWrites { throw VaultError.fileAccess }
        var payload = data
        if corruptWrites { payload[payload.count - 1] ^= 1 }
        try base.writeAtomically(payload, to: url)
    }
}

/// Models a real OS provider that may block waiting for a permission decision.
private final class ExplicitUnlockTestKeys: VaultKeyUnlocking, @unchecked Sendable {
    let requiresExplicitUnlock = true
    private let lock = NSLock()
    private let permission = DispatchSemaphore(value: 0)
    private var value: Data?
    private var syncCalls = 0
    private var reads = 0
    private var creations = 0
    private var mainThreadUsed = false
    init(key: Data? = nil) { value = key }
    var synchronousCalls: Int { lock.withLock { syncCalls } }
    var interactiveReads: Int { lock.withLock { reads } }
    var interactiveCreations: Int { lock.withLock { creations } }
    var usedMainThread: Bool { lock.withLock { mainThreadUsed } }
    var started: Bool { lock.withLock { reads > 0 } }
    func allowAccess() { permission.signal() }
    func loadKey() throws -> Data? {
        lock.withLock { syncCalls += 1 }
        throw VaultError.locked
    }
    func storeKey(_ data: Data) throws {
        lock.withLock { syncCalls += 1 }
        throw VaultError.locked
    }
    func loadKeyAllowingUserInteraction() throws -> Data? {
        lock.withLock { reads += 1; mainThreadUsed = mainThreadUsed || Thread.isMainThread }
        guard permission.wait(timeout: .now() + 5) == .success else { throw VaultError.locked }
        return lock.withLock { value }
    }
    func storeKeyAllowingUserInteraction(_ data: Data) throws {
        try lock.withLock {
            mainThreadUsed = mainThreadUsed || Thread.isMainThread
            guard value == nil else { throw VaultError.keyAlreadyExists }
            value = data; creations += 1
        }
    }
}
