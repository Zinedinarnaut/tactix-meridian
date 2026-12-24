import CryptoKit
import Foundation
import Observation

struct PhoneBannerRecord: Codable {
    let version: Int
    let scope: String
    let imageData: Data
    let updatedAt: Date
}

/// The injected vault supplies browser-profile isolation; the record supplies account isolation.
@MainActor @Observable final class PhoneBannerStore {
    static let shared = PhoneBannerStore(vault: .shared)
    private(set) var errorMessage: String?
    private(set) var isImporting = false
    private var images: [String: PhoneBannerImage] = [:]
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var loaded = Set<String>()
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var importCount = 0
    @ObservationIgnored private var localEdits: [String: Int] = [:]

    init(vault: EncryptedVault) { self.vault = vault }

    var storageAvailable: Bool { vault.state == .ready }

    func image(for userID: String?) -> PhoneBannerImage? { images[Self.scope(for: userID)] }
    func hasImage(for userID: String?) -> Bool { image(for: userID) != nil }
    func clearError() { errorMessage = nil }

    nonisolated static func scope(for userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return "local:personal" }
        return "household:" + userID
    }
    nonisolated static func recordKey(for userID: String?) -> String {
        "phone-profile-banner-" + SHA256.hash(data: Data(scope(for: userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func originalData(for userID: String?) throws -> Data? {
        guard let record = try vault.read(PhoneBannerRecord.self, key: Self.recordKey(for: userID)) else { return nil }
        guard record.version == 1, record.scope == Self.scope(for: userID) else { throw PhoneBannerError.invalidImage }
        return record.imageData
    }

    func load(for userID: String?, force: Bool = false) async {
        let scope = Self.scope(for: userID)
        guard (force || !loaded.contains(scope)), !loading.contains(scope) else { return }
        loading.insert(scope)
        let generation = generations[scope, default: 0]
        defer { loading.remove(scope) }
        do {
            guard let record = try vault.read(PhoneBannerRecord.self, key: Self.recordKey(for: userID)) else {
                guard generations[scope, default: 0] == generation, !Task.isCancelled else { return }
                images.removeValue(forKey: scope); loaded.insert(scope); errorMessage = nil
                return
            }
            guard record.version == 1, record.scope == scope else { throw PhoneBannerError.invalidImage }
            let decoded = try await Task.detached(priority: .utility) { try PhoneBannerDecoder.decode(record.imageData) }.value
            guard generations[scope, default: 0] == generation, !Task.isCancelled else { return }
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
        } catch {
            if generations[scope, default: 0] == generation, !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    /// Decode completely before changing either the encrypted record or the displayed cover.
    func setImage(_ data: Data, for userID: String?) async throws {
        let scope = Self.scope(for: userID)
        generations[scope, default: 0] += 1
        let generation = generations[scope, default: 0]
        localEdits[scope, default: 0] += 1; importCount += 1; isImporting = true
        defer { localEdits[scope, default: 0] -= 1; importCount -= 1; isImporting = importCount > 0 }
        do {
            let decoded = try await Task.detached(priority: .userInitiated) { try PhoneBannerDecoder.decode(data) }.value
            guard generations[scope, default: 0] == generation, !Task.isCancelled else { throw PhoneBannerError.superseded }
            try vault.write(PhoneBannerRecord(version: 1, scope: scope, imageData: data, updatedAt: Date()), key: Self.recordKey(for: userID))
            // Invalidate any load that read the earlier record while decoding this selection.
            generations[scope, default: 0] += 1
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        } catch {
            if generations[scope, default: 0] == generation, !Task.isCancelled, error as? PhoneBannerError != .superseded {
                errorMessage = error.localizedDescription
            }
            throw error
        }
    }

    func removeImage(for userID: String?) {
        let scope = Self.scope(for: userID)
        generations[scope, default: 0] += 1
        do {
            try vault.remove(key: Self.recordKey(for: userID))
            images.removeValue(forKey: scope); loaded.insert(scope); errorMessage = nil
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        } catch { errorMessage = error.localizedDescription }
    }

    func applySyncedImage(_ data: Data?, for userID: String, ifCurrent expected: Data?) async throws -> Bool {
        let scope = Self.scope(for: userID)
        guard localEdits[scope, default: 0] == 0 else { return false }
        let generation = generations[scope, default: 0]
        let decoded: PhoneBannerImage?
        if let data { decoded = try await Task.detached(priority: .utility) { try PhoneBannerDecoder.decode(data) }.value }
        else { decoded = nil }
        guard generations[scope, default: 0] == generation, localEdits[scope, default: 0] == 0, !Task.isCancelled,
              try originalData(for: userID) == expected else { return false }
        if let data {
            try vault.write(PhoneBannerRecord(version: 1, scope: scope, imageData: data, updatedAt: Date()), key: Self.recordKey(for: userID))
        } else { try vault.remove(key: Self.recordKey(for: userID)) }
        generations[scope, default: 0] += 1
        if let decoded { images[scope] = decoded } else { images.removeValue(forKey: scope) }
        loaded.insert(scope); errorMessage = nil
        NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        return true
    }
}
