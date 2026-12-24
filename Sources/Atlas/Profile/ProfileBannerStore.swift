import AppKit
import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

struct ProfileBannerRecord: Codable {
    let version: Int
    let scope: String
    let imageData: Data
    let updatedAt: Date
}

/// The injected vault supplies browser-profile isolation; each record adds account isolation.
/// Banner records never share names or mutate data with the existing avatar store.
@MainActor @Observable final class ProfileBannerStore {
    static let shared = ProfileBannerStore()
    private(set) var errorMessage: String?
    private(set) var isImporting = false
    private var images: [String: ProfileBannerImage] = [:]
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var loaded = Set<String>()
    @ObservationIgnored private var knownUsers: [String: String?] = [:]
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var choosing = Set<String>()

    init(vault: EncryptedVault? = nil) { self.vault = vault ?? .shared }

    func image(for userID: String?) -> ProfileBannerImage? { images[Self.scope(for: userID)] }
    func hasImage(for userID: String?) -> Bool { image(for: userID) != nil }
    func clearError() { errorMessage = nil }

    nonisolated static func scope(for userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return "local:personal" }
        return "household:" + userID
    }
    nonisolated static func recordKey(for userID: String?) -> String {
        "profile-banner-" + SHA256.hash(data: Data(scope(for: userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func originalData(for userID: String?) throws -> Data? {
        guard vault.state == .ready else { throw vault.state.isLocked ? VaultError.locked : VaultError.fileAccess }
        guard let record = try vault.read(ProfileBannerRecord.self, key: Self.recordKey(for: userID)) else { return nil }
        guard record.version == 1, record.scope == Self.scope(for: userID) else { throw ProfileBannerError.invalidImage }
        return record.imageData
    }

    func load(for userID: String?, force: Bool = false) async {
        let scope = Self.scope(for: userID)
        knownUsers.updateValue(userID, forKey: scope)
        guard (force || !loaded.contains(scope)), !loading.contains(scope) else { return }
        loading.insert(scope)
        let generation = generations[scope, default: 0]
        defer { loading.remove(scope) }
        do {
            guard let record = try vault.read(ProfileBannerRecord.self, key: Self.recordKey(for: userID)) else {
                guard generation == generations[scope, default: 0], !Task.isCancelled else { return }
                images.removeValue(forKey: scope); loaded.insert(scope); errorMessage = nil
                return
            }
            guard record.version == 1, record.scope == scope else { throw ProfileBannerError.invalidImage }
            let decoded = try await Task.detached(priority: .utility) { try ProfileBannerDecoder.decode(record.imageData, limits: .stored) }.value
            guard generation == generations[scope, default: 0], !Task.isCancelled else { return }
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
        } catch {
            if generation == generations[scope, default: 0], !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    /// Retry only known account scopes after the existing vault has been unlocked.
    func reload() async {
        for userID in Array(knownUsers.values) { await load(for: userID, force: true) }
    }

    func chooseImage(for userID: String?) async {
        guard !isImporting else { return }
        let scope = Self.scope(for: userID)
        generations[scope, default: 0] += 1
        choosing.insert(scope)
        isImporting = true; errorMessage = nil
        defer {
            isImporting = false; choosing.remove(scope)
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        }
        let panel = NSOpenPanel()
        panel.title = "Choose a profile banner"
        panel.prompt = "Choose banner"
        panel.message = "PNG, JPEG, HEIC or GIF · Up to 100 MB and 100 MP · 16,384 px per side\nMeridian sizes large banners for sync and uses the first frame of animations."
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .gif]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return }
        do { try await importImage(at: url, for: userID) }
        catch { if error as? ProfileBannerError != .superseded { errorMessage = error.localizedDescription } }
    }

    func importImage(at url: URL, for userID: String?) async throws {
        try await saveImport(for: userID) { try ProfileBannerDecoder.readFile(at: url) }
    }

    func setImage(_ data: Data, for userID: String?) async throws {
        try await saveImport(for: userID) { data }
    }

    /// Claim the generation before opening a potentially large file. A later
    /// choice or removal wins even if the first disk read is still in flight.
    private func saveImport(for userID: String?, read: @escaping @Sendable () throws -> Data) async throws {
        let scope = Self.scope(for: userID)
        knownUsers.updateValue(userID, forKey: scope)
        generations[scope, default: 0] += 1
        let generation = generations[scope, default: 0]
        do {
            let decoded = try await Task.detached(priority: .userInitiated) {
                try ProfileBannerDecoder.prepareImport(read())
            }.value
            guard generation == generations[scope, default: 0], !Task.isCancelled else { throw ProfileBannerError.superseded }
            try vault.write(ProfileBannerRecord(version: 1, scope: scope, imageData: decoded.data, updatedAt: Date()), key: Self.recordKey(for: userID))
            // Also invalidate loads that started while the new image was being decoded.
            generations[scope, default: 0] += 1
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        } catch {
            if error as? ProfileBannerError != .superseded, generation == generations[scope, default: 0] {
                errorMessage = error.localizedDescription
            }
            throw error
        }
    }

    func applySyncedImage(_ data: Data?, for userID: String, ifCurrent expected: Data?) async throws -> Bool {
        let scope = Self.scope(for: userID)
        let generation = generations[scope, default: 0]
        guard !choosing.contains(scope), !Task.isCancelled else { return false }
        let decoded: ProfileBannerImage?
        if let data { decoded = try await Task.detached(priority: .utility) { try ProfileBannerDecoder.decode(data, limits: .stored) }.value }
        else { decoded = nil }
        guard generation == generations[scope, default: 0], !choosing.contains(scope), !Task.isCancelled,
              try originalData(for: userID) == expected else { return false }
        if data == expected { return true }
        if let data {
            try vault.write(ProfileBannerRecord(version: 1, scope: scope, imageData: data, updatedAt: Date()), key: Self.recordKey(for: userID))
        } else {
            try vault.remove(key: Self.recordKey(for: userID))
        }
        generations[scope, default: 0] += 1
        knownUsers.updateValue(userID, forKey: scope)
        images[scope] = decoded; loaded.insert(scope); errorMessage = nil
        NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        return true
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
}
