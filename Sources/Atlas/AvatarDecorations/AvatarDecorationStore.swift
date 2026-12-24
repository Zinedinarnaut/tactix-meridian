import CryptoKit
import Foundation
import Observation

struct AvatarDecorationRecord: Codable {
    let version: Int
    let scope: String
    let selection: AvatarDecorationSelection
}

@MainActor @Observable final class AvatarDecorationStore {
    let catalog: AvatarDecorationCatalog
    private(set) var errorMessage: String?
    private var selections: [String: String] = [:]
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var loaded = Set<String>()
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var edits: [UUID: String] = [:]
    @ObservationIgnored let assets: AvatarDecorationAssets

    init(vault: EncryptedVault, catalog: AvatarDecorationCatalog = .bundled) {
        self.vault = vault; self.catalog = catalog
        assets = AvatarDecorationAssets(vault: vault, catalog: catalog)
    }
    var storageAvailable: Bool { vault.state == .ready }
    func selectedID(for userID: String?) -> String? { selections[Self.scope(for: userID)] }
    func clearError() { errorMessage = nil }
    nonisolated static func scope(for userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return "local:personal" }
        return "household:" + userID
    }
    nonisolated static func recordKey(for userID: String?) -> String {
        "avatar-decoration-" + SHA256.hash(data: Data(scope(for: userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func originalData(for userID: String?) throws -> Data? {
        guard storageAvailable else { throw vault.state.isLocked ? VaultError.locked : VaultError.fileAccess }
        guard let record = try vault.read(AvatarDecorationRecord.self, key: Self.recordKey(for: userID)) else { return nil }
        guard record.version == 1, record.scope == Self.scope(for: userID) else { throw AvatarDecorationError.invalidSelection }
        return try record.selection.encoded()
    }
    func load(for userID: String?, force: Bool = false) async {
        let scope = Self.scope(for: userID)
        guard force || !loaded.contains(scope) else { return }
        do {
            let selection = try originalData(for: userID).map { try AvatarDecorationSelection.decode($0) }
            selections[scope] = selection?.id; loaded.insert(scope); errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }
    func setSelection(_ id: String?, for userID: String?) throws {
        let scope = Self.scope(for: userID)
        guard storageAvailable else { throw VaultError.locked }
        do {
            if let id {
                let selection = AvatarDecorationSelection(id: id)
                _ = try selection.encoded()
                try vault.write(AvatarDecorationRecord(version: 1, scope: scope, selection: selection), key: Self.recordKey(for: userID))
            } else { try vault.remove(key: Self.recordKey(for: userID)) }
            generations[scope, default: 0] += 1
            selections[scope] = id; loaded.insert(scope); errorMessage = nil
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        } catch { errorMessage = error.localizedDescription; throw error }
    }
    func applySyncedSelection(_ data: Data?, for userID: String, ifCurrent expected: Data?) async throws -> Bool {
        let scope = Self.scope(for: userID)
        guard !edits.values.contains(scope), !Task.isCancelled else { return false }
        let selection = try data.map { try AvatarDecorationSelection.decode($0) }
        guard try originalData(for: userID) == expected else { return false }
        // Metadata parsing and authenticated compare/write are synchronous on the same actor.
        try setSelection(selection?.id, for: userID)
        return true
    }
    func beginEditing(for userID: String?) -> UUID {
        let scope = Self.scope(for: userID), token = UUID()
        generations[scope, default: 0] += 1; edits[token] = scope
        return token
    }
    func endEditing(_ token: UUID) {
        guard edits.removeValue(forKey: token) != nil else { return }
        NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
    }
}
