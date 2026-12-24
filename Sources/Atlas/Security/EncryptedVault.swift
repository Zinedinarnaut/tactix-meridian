import Foundation
import CryptoKit
import Observation

enum VaultError: LocalizedError, Equatable {
    case locked, missingKey, invalidKey, keyAlreadyExists, invalidRecordName
    case corruptRecord, unsupportedFormat, fileAccess, verificationFailed, legacyConflict
    case keychain(Int32)

    var errorDescription: String? {
        switch self {
        case .locked:
            #if os(iOS)
            "Saved data is locked. Unlock your iPhone, then try again."
            #else
            "Encrypted data is locked. Unlock your device or allow TACTIX Meridian in the macOS Keychain prompt, then try again."
            #endif
        case .missingKey: "The original encryption key is unavailable. Existing encrypted files have been preserved; restore access to the original keychain."
        case .invalidKey: "The stored encryption key could not be used. Existing data has been preserved."
        case .keyAlreadyExists: "An encryption key already exists. It has not been replaced."
        case .invalidRecordName: "The encrypted record name is invalid."
        case .corruptRecord, .unsupportedFormat, .verificationFailed: "Encrypted data could not be verified. Existing files have been preserved."
        case .legacyConflict: "A legacy copy needs review. Both copies have been preserved."
        case .fileAccess: "Encrypted storage could not be accessed. Existing files have been preserved."
        case .keychain: "The encryption key could not be accessed in Keychain. Existing data has been preserved."
        }
    }
}

enum VaultState: Equatable {
    case ready
    case locked
    case failed(String)
    var message: String? {
        switch self {
        case .ready: nil
        case .locked: VaultError.locked.localizedDescription
        case .failed(let message): message
        }
    }
    var isLocked: Bool { self == .locked }
}

/// Authenticated local records, independent of Chromium's cookie/profile keys.
/// CryptoKit and SecItem APIs are shared with a future iOS client.
@MainActor @Observable final class EncryptedVault {
    #if ATLAS_ISOLATION_TEST
    typealias DefaultKeyStore = MemoryVaultKeyStore
    #else
    typealias DefaultKeyStore = KeychainVaultKeyStore
    #endif
    static let shared = EncryptedVault()
    nonisolated static var applicationDirectory: URL {
        #if ATLAS_ISOLATION_TEST
        guard let run = Bundle.main.object(forInfoDictionaryKey: "AtlasTestRun") as? String, UUID(uuidString: run) != nil else {
            preconditionFailure("The isolation fixture needs a disposable root")
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("atlas-ui-test-" + run, isDirectory: true)
        #else
        let folder = "NativeAtlas"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)
        #endif
    }
    nonisolated static var defaultDirectory: URL {
        applicationDirectory.appendingPathComponent("Encrypted", isDirectory: true)
    }
    let directory: URL
    private(set) var state: VaultState = .ready
    private(set) var isUnlocking = false
    @ObservationIgnored private let keyStore: any VaultKeyStoring
    @ObservationIgnored private let files: any VaultFileAccess
    @ObservationIgnored private var cachedKey: SymmetricKey?
    @ObservationIgnored private var unlockTask: Task<Data, Error>?
    @ObservationIgnored private let profileContext: String?
    #if ATLAS_RUST_DOT
    // Scoped with the vault so all windows share the same ordering barrier.
    @ObservationIgnored let dotArchive = DotArchiveWriter()
    #endif
    private nonisolated static let header = Data([0x43, 0x54, 0x4f, 0x53, 0x56, 0x4c, 0x54, 0x01])

    init(directory: URL = EncryptedVault.defaultDirectory,
         keyStore: any VaultKeyStoring = DefaultKeyStore(),
         files: any VaultFileAccess = SecureVaultFiles(), profileContext: String? = nil) {
        self.directory = directory
        self.keyStore = keyStore
        self.files = files
        self.profileContext = profileContext
    }

    /// Reuses the app's original master key, while binding ciphertext to this
    /// profile's UUID and keeping files in a separate private directory.
    func scopedProfile(_ id: UUID) -> EncryptedVault {
        let scope = id.uuidString.lowercased()
        let scoped = EncryptedVault(directory: directory.appendingPathComponent("Profiles/" + scope, isDirectory: true),
            keyStore: keyStore, files: files, profileContext: "profile/" + scope)
        scoped.cachedKey = cachedKey
        scoped.state = cachedKey == nil ? .locked : .ready
        return scoped
    }

    func read<T: Decodable>(_ type: T.Type, key name: String) throws -> T? {
        try operation {
            guard let plaintext = try readData(key: name) else { return nil }
            return try decode(type, from: plaintext)
        }
    }

    func write<T: Encodable>(_ value: T, key name: String) throws {
        try operation { try writeData(JSONEncoder().encode(value), key: name) }
    }

    func remove(key name: String) throws {
        try operation {
            let url = try recordURL(for: name)
            guard files.exists(url) else { return }
            _ = try readData(key: name) // Never silently discard an unreadable/corrupt record.
            try files.remove(url)
        }
    }

    /// The legacy source is never consulted if the encrypted record fails authentication.
    func readMigrating<T: Codable>(_ type: T.Type, key name: String,
                                  legacyData: () throws -> Data?, removeLegacy: () throws -> Void) throws -> T? {
        try operation {
            if let plaintext = try readData(key: name) {
                let value = try decode(type, from: plaintext)
                if let old = try legacyData() {
                    if old != plaintext {
                        // Preserve a differing leftover copy under authenticated encryption.
                        _ = try decode(type, from: old)
                        let backup = name + "-legacy-copy"
                        if let existing = try readData(key: backup), existing != old { throw VaultError.legacyConflict }
                        try writeData(old, key: backup)
                    }
                    try removeLegacy()
                }
                return value
            }
            guard let old = try legacyData() else { return nil }
            let value = try decode(type, from: old)
            try writeData(old, key: name) // Includes disk read-back/authentication verification.
            guard try readData(key: name) == old else { throw VaultError.verificationFailed }
            try removeLegacy()
            return value
        }
    }

    func readMigrating<T: Codable>(_ type: T.Type, key name: String, legacyURL: URL) throws -> T? {
        try readMigrating(type, key: name, legacyData: {
            guard files.exists(legacyURL) else { return nil }
            return try files.read(legacyURL)
        }, removeLegacy: { try files.remove(legacyURL) })
    }

    /// Explicit OS permission flow. No keychain UI runs on the main actor.
    /// Callers reload their stores after this succeeds; an absent old key is never reset.
    func unlock() async throws {
        if cachedKey != nil, state == .ready { return }
        var ownsTask = false
        defer {
            if ownsTask { unlockTask = nil; isUnlocking = false }
        }
        do {
            let task: Task<Data, Error>
            if let pending = unlockTask { task = pending }
            else {
                let mayCreate = try !files.hasEncryptedRecords(in: directory)
                let store = keyStore
                task = Task.detached(priority: .userInitiated) {
                    try Self.obtainKey(from: store, allowInteraction: true, mayCreate: mayCreate)
                }
                unlockTask = task
                isUnlocking = true
                ownsTask = true
            }
            let data = try await task.value
            // OS authorization belongs to the shared vault, not a window's lifetime.
            // Cache a granted key even if the initiating view task was cancelled.
            cachedKey = SymmetricKey(data: data)
            state = .ready
        } catch {
            recordFailure(error)
            throw mapped(error)
        }
    }

    func recordURL(for name: String) throws -> URL {
        guard !name.isEmpty, name.count <= 120,
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0) }) else { throw VaultError.invalidRecordName }
        return directory.appendingPathComponent(name + ".ctvault", isDirectory: false)
    }

    /// Immutable capability for a single profile and record. Background writers
    /// never access the keychain, UI state or an unscoped vault.
    struct RecordCipher: Sendable {
        fileprivate let key: SymmetricKey
        fileprivate let context: Data

        func open(_ payload: Data) throws -> Data {
            let header = EncryptedVault.header
            guard payload.count > header.count + 28 else { throw VaultError.corruptRecord }
            guard payload.prefix(header.count) == header else { throw VaultError.unsupportedFormat }
            do {
                let box = try AES.GCM.SealedBox(combined: payload.dropFirst(header.count))
                return try AES.GCM.open(box, using: key, authenticating: context)
            } catch { throw VaultError.corruptRecord }
        }

        func seal(_ plaintext: Data) throws -> Data {
            let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: context)
            guard let combined = sealed.combined else { throw VaultError.verificationFailed }
            return EncryptedVault.header + combined
        }
    }

    private func cipher(for name: String, mayCreate: Bool) throws -> RecordCipher {
        try RecordCipher(key: encryptionKey(mayCreate: mayCreate), context: authenticatedContext(for: name))
    }

    #if ATLAS_RUST_DOT
    /// Use the same legacy migration and decoder as older releases. Keep
    /// the exact authenticated ciphertext, scoped to one LibraryStore.
    func readSession(legacyURL: URL) throws -> (BrowserSession?, Data?) {
        let name = "browser-session"
        if !(files is SecureVaultFiles) || files.exists(legacyURL) {
            let value = try readMigrating(BrowserSession.self, key: name, legacyURL: legacyURL)
            guard files is SecureVaultFiles else { return (value, nil) }
        }
        return try readSnapshot(BrowserSession.self, key: name)
    }

    /// Unchanged saves still compare the authenticated envelope with disk
    /// under the writer lock. Never fall back to a blind write on conflict.
    func writeSession(_ value: BrowserSession, previous: Data?) throws -> Data? {
        let name = "browser-session"
        guard files is SecureVaultFiles else {
            try write(value, key: name)
            return nil
        }
        return try operation {
            let plaintext = try SessionCore.encode(value) ?? JSONEncoder().encode(value)
            let cipher = try cipher(for: name, mayCreate: cachedKey == nil && !files.hasEncryptedRecords(in: directory))
            if let previous, previous.count == plaintext.count + Self.header.count + 28,
               try cipher.open(previous) == plaintext {
                try SessionCore.commit(directory: directory, previous: previous, next: previous)
                return previous
            }
            let payload = try cipher.seal(plaintext)
            try files.prepareDirectory(directory)
            try SessionCore.commit(directory: directory, previous: previous ?? Data(), next: payload)
            let stored = try files.read(recordURL(for: name))
            guard stored == payload, try cipher.open(stored) == plaintext else {
                throw VaultError.verificationFailed
            }
            return stored
        }
    }

    func backgroundCipher(for name: String) throws -> RecordCipher? {
        guard files is SecureVaultFiles else { return nil } // custom stores own their write semantics
        return try operation {
            guard state == .ready else { throw VaultError.locked }
            _ = try recordURL(for: name)
            return try cipher(for: name, mayCreate: cachedKey == nil && !files.hasEncryptedRecords(in: directory))
        }
    }

    /// The exact authenticated envelope is the compare-before-replace baseline.
    func readSnapshot<T: Decodable>(_ type: T.Type, key name: String) throws -> (T?, Data?) {
        try operation {
            let url = try recordURL(for: name)
            guard files.exists(url) else { return (nil, nil) }
            let payload = try files.read(url)
            let plaintext = try openRecord(payload, name: name)
            return (try decode(type, from: plaintext), payload)
        }
    }
    #endif

    private func readData(key name: String) throws -> Data? {
        let url = try recordURL(for: name)
        guard files.exists(url) else { return nil }
        return try openRecord(files.read(url), name: name)
    }

    private func openRecord(_ payload: Data, name: String) throws -> Data {
        // Reject unrecognised records before interacting with Keychain.
        guard payload.count > Self.header.count + 28 else { throw VaultError.corruptRecord }
        guard payload.prefix(Self.header.count) == Self.header else { throw VaultError.unsupportedFormat }
        return try cipher(for: name, mayCreate: false).open(payload)
    }

    private func writeData(_ plaintext: Data, key name: String) throws {
        let url = try recordURL(for: name)
        if files.exists(url) { _ = try readData(key: name) }
        try files.prepareDirectory(directory)
        let payload = try cipher(for: name, mayCreate: !files.hasEncryptedRecords(in: directory)).seal(plaintext)
        try files.writeAtomically(payload, to: url)
        guard try readData(key: name) == plaintext else { throw VaultError.verificationFailed }
    }

    private func authenticatedContext(for name: String) -> Data {
        Self.header + Data(("ctOS.local-record/" + (profileContext.map { $0 + "/" } ?? "") + name).utf8)
    }

    private func encryptionKey(mayCreate: Bool) throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        guard !keyStore.requiresExplicitUnlock else { throw VaultError.locked }
        let data = try Self.obtainKey(from: keyStore, allowInteraction: false, mayCreate: mayCreate)
        let key = SymmetricKey(data: data)
        cachedKey = key
        return key
    }

    nonisolated private static func obtainKey(from store: any VaultKeyStoring,
                                              allowInteraction: Bool, mayCreate: Bool) throws -> Data {
        let interactive = allowInteraction ? store as? any VaultKeyUnlocking : nil
        let existing: Data?
        if let interactive { existing = try interactive.loadKeyAllowingUserInteraction() }
        else { existing = try store.loadKey() }
        if let existing {
            guard existing.count == 32 else { throw VaultError.invalidKey }
            return existing
        }
        guard mayCreate else { throw VaultError.missingKey }
        let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        do {
            if let interactive { try interactive.storeKeyAllowingUserInteraction(generated) }
            else { try store.storeKey(generated) }
            return generated
        } catch VaultError.keyAlreadyExists {
            let winner: Data?
            if let interactive { winner = try interactive.loadKeyAllowingUserInteraction() }
            else { winner = try store.loadKey() }
            guard let winner, winner.count == 32 else { throw VaultError.invalidKey }
            return winner
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw VaultError.corruptRecord }
    }
    private func operation<T>(_ work: () throws -> T) throws -> T {
        do { return try work() }
        catch { recordFailure(error); throw mapped(error) }
    }
    private func mapped(_ error: Error) -> VaultError { error as? VaultError ?? .fileAccess }
    private func recordFailure(_ error: Error) {
        let error = mapped(error)
        state = error == .locked ? .locked : .failed(error.localizedDescription)
    }
}
