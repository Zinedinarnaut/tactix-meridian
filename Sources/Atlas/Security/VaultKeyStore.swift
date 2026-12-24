import Foundation
import CryptoKit
import Security
import LocalAuthentication

/// Providers that can contact an OS service must be unlocked off the UI actor.
protocol VaultKeyStoring: Sendable {
    var requiresExplicitUnlock: Bool { get }
    func loadKey() throws -> Data?
    /// Create only. Implementations must never replace an existing key.
    func storeKey(_ data: Data) throws
}

extension VaultKeyStoring {
    var requiresExplicitUnlock: Bool { false }
}

protocol VaultKeyUnlocking: VaultKeyStoring {
    func loadKeyAllowingUserInteraction() throws -> Data?
    func storeKeyAllowingUserInteraction(_ data: Data) throws
}

struct KeychainVaultKeyStore: VaultKeyUnlocking {
    enum StorageMode: Sendable {
        /// Explicit compatibility mode: file-based login Keychain, not a device-only class.
        case macOSLoginKeychain
        /// Requires app signing/access-group authorization on macOS; never falls back.
        case dataProtection
    }
    // Never rely on an authentication-UI flag to make a synchronous OS call safe.
    // All real Keychain access is performed by EncryptedVault.unlock's worker task.
    var requiresExplicitUnlock: Bool { true }
    let mode: StorageMode
    init(mode: StorageMode = Self.platformDefault) { self.mode = mode }
    static var platformDefault: StorageMode {
        #if os(macOS)
        .macOSLoginKeychain
        #else
        .dataProtection
        #endif
    }
    // Separate from Chromium Safe Storage; retained across app display-name changes.
    private let service = "com.ziz.native-atlas.encrypted-vault"
    private let account = "local-data-aes256-v1"

    func loadKey() throws -> Data? { try load(allowInteraction: false) }
    func loadKeyAllowingUserInteraction() throws -> Data? { try load(allowInteraction: true) }
    func storeKey(_ data: Data) throws { try store(data, allowInteraction: false) }
    func storeKeyAllowingUserInteraction(_ data: Data) throws { try store(data, allowInteraction: true) }

    private var identity: [String: Any] {
        var attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false]
        if mode == .dataProtection { attributes[kSecUseDataProtectionKeychain as String] = true }
        return attributes
    }

    private func load(allowInteraction: Bool) throws -> Data? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowInteraction {
            // Defense in depth only. Legacy Keychain may still block despite this flag;
            // the vault's requiresExplicitUnlock policy keeps this call off the UI actor.
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard let data = item as? Data, data.count == 32 else { throw VaultError.invalidKey }
        return data
    }

    private func store(_ data: Data, allowInteraction: Bool) throws {
        guard data.count == 32 else { throw VaultError.invalidKey }
        var attributes = identity
        attributes[kSecValueData as String] = data
        if mode == .dataProtection {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            attributes[kSecUseAuthenticationContext as String] = context
        }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem { throw VaultError.keyAlreadyExists }
        try Self.check(status)
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        if [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled, errSecNotAvailable].contains(status) {
            throw VaultError.locked
        }
        throw VaultError.keychain(status)
    }
}

/// Injectable, process-local key store for unit tests; never selected automatically.
final class MemoryVaultKeyStore: VaultKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var locked = false
    private var creations = 0

    init(key: Data? = nil, locked: Bool = false) { data = key; self.locked = locked }
    var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }
    var creationCount: Int { lock.withLock { creations } }
    func loadKey() throws -> Data? {
        try lock.withLock {
            if locked { throw VaultError.locked }
            return data
        }
    }
    func storeKey(_ key: Data) throws {
        try lock.withLock {
            if locked { throw VaultError.locked }
            guard data == nil else { throw VaultError.keyAlreadyExists }
            guard key.count == 32 else { throw VaultError.invalidKey }
            data = key
            creations += 1
        }
    }
}
