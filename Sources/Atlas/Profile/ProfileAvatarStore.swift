import AppKit
import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

struct ProfileAvatarRecord: Codable {
    let version: Int
    let scope: String
    let imageData: Data
    let updatedAt: Date
}

@MainActor @Observable final class ProfileAvatarStore {
    static let shared = ProfileAvatarStore()
    let decorations: AvatarDecorationStore
    private(set) var errorMessage: String?
    private(set) var isImporting = false
    private var images: [String: ProfileAvatarImage] = [:]
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private var loaded = Set<String>()
    @ObservationIgnored private var knownUsers: [String: String?] = [:]
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var choosing = Set<String>()

    init(vault: EncryptedVault? = nil) {
        let selectedVault = vault ?? .shared
        self.vault = selectedVault; decorations = AvatarDecorationStore(vault: selectedVault)
    }

    func image(for userID: String?) -> ProfileAvatarImage? { images[Self.scope(for: userID)] }
    func hasImage(for userID: String?) -> Bool { image(for: userID) != nil }
    func isAnimated(for userID: String?) -> Bool { image(for: userID)?.isAnimated == true }
    func clearError() { errorMessage = nil }

    /// A nil account has an independent local personal avatar, never another account's picture.
    nonisolated static func scope(for userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return "local:personal" }
        return "household:" + userID
    }
    nonisolated static func recordKey(for userID: String?) -> String {
        "profile-avatar-" + SHA256.hash(data: Data(scope(for: userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads the authenticated account record, never treating a locked or invalid record as an absent picture.
    func originalData(for userID: String?) throws -> Data? {
        guard vault.state == .ready else { throw vault.state.isLocked ? VaultError.locked : VaultError.fileAccess }
        guard let record = try vault.read(ProfileAvatarRecord.self, key: Self.recordKey(for: userID)) else { return nil }
        guard record.version == 1, record.scope == Self.scope(for: userID) else { throw ProfileAvatarError.invalidImage }
        return record.imageData
    }

    func load(for userID: String?, force: Bool = false) async {
        await decorations.load(for: userID, force: force)
        let scope = Self.scope(for: userID)
        // Dictionary values must retain the nil local scope too.
        knownUsers.updateValue(userID, forKey: scope)
        guard (force || !loaded.contains(scope)), !loading.contains(scope) else { return }
        loading.insert(scope)
        let generation = generations[scope, default: 0]
        defer { loading.remove(scope) }
        do {
            guard let record = try vault.read(ProfileAvatarRecord.self, key: Self.recordKey(for: userID)) else {
                guard generation == generations[scope, default: 0], !Task.isCancelled else { return }
                images.removeValue(forKey: scope); loaded.insert(scope); errorMessage = nil
                return
            }
            guard record.version == 1, record.scope == scope else { throw ProfileAvatarError.invalidImage }
            let decoded = try await Task.detached(priority: .utility) { try ProfileAvatarDecoder.decode(record.imageData) }.value
            guard generation == generations[scope, default: 0], !Task.isCancelled else { return }
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
        } catch {
            if generation == generations[scope, default: 0], !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    /// Called after the shared vault's existing asynchronous unlock completes.
    func reload() async {
        let users = Array(knownUsers.values)
        for userID in users { await load(for: userID, force: true) }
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
        panel.title = "Choose a profile picture"
        panel.prompt = "Choose picture"
        panel.message = "PNG, JPEG, HEIC, GIF, or animated PNG · Up to 5 MB · Stored encrypted on this Mac"
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .gif]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return }
        do { try await importImage(at: url, for: userID) }
        catch { if error as? ProfileAvatarError != .superseded { errorMessage = error.localizedDescription } }
    }

    func importImage(at url: URL, for userID: String?) async throws {
        guard url.isFileURL else { throw ProfileAvatarError.fileAccess }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw ProfileAvatarError.fileAccess }
            guard let size = values.fileSize, size <= ProfileAvatarLimits().maximumBytes else { throw ProfileAvatarError.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: ProfileAvatarLimits().maximumBytes + 1) ?? Data()
        } catch let error as ProfileAvatarError { throw error }
        catch { throw ProfileAvatarError.fileAccess }
        try await setImage(data, for: userID)
    }

    /// Validation finishes before any encrypted record or currently displayed image changes.
    func setImage(_ data: Data, for userID: String?) async throws {
        let scope = Self.scope(for: userID)
        knownUsers.updateValue(userID, forKey: scope)
        generations[scope, default: 0] += 1
        let generation = generations[scope, default: 0]
        do {
            let decoded = try await Task.detached(priority: .userInitiated) { try ProfileAvatarDecoder.decode(data) }.value
            guard generations[scope, default: 0] == generation, !Task.isCancelled else { throw ProfileAvatarError.superseded }
            let record = ProfileAvatarRecord(version: 1, scope: scope, imageData: data, updatedAt: Date())
            try vault.write(record, key: Self.recordKey(for: userID))
            generations[scope, default: 0] += 1
            images[scope] = decoded; loaded.insert(scope); errorMessage = nil
            NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        } catch {
            if error as? ProfileAvatarError != .superseded, generation == generations[scope, default: 0] {
                errorMessage = error.localizedDescription
            }
            throw error
        }
    }

    /// A downloaded picture is applied only if the user has not changed or started choosing a picture meanwhile.
    func applySyncedImage(_ data: Data?, for userID: String, ifCurrent expected: Data?) async throws -> Bool {
        let scope = Self.scope(for: userID)
        let generation = generations[scope, default: 0]
        guard !choosing.contains(scope), !Task.isCancelled else { return false }
        let decoded: ProfileAvatarImage?
        if let data { decoded = try await Task.detached(priority: .utility) { try ProfileAvatarDecoder.decode(data) }.value }
        else { decoded = nil }
        guard generation == generations[scope, default: 0], !choosing.contains(scope), !Task.isCancelled,
              try originalData(for: userID) == expected else { return false }
        if data == expected { return true }
        if let data {
            try vault.write(ProfileAvatarRecord(version: 1, scope: scope, imageData: data, updatedAt: Date()), key: Self.recordKey(for: userID))
        } else {
            try vault.remove(key: Self.recordKey(for: userID))
        }
        generations[scope, default: 0] += 1
        knownUsers.updateValue(userID, forKey: scope)
        images[scope] = decoded; loaded.insert(scope); errorMessage = nil
        NotificationCenter.default.post(name: .atlasProfileMediaChanged, object: self)
        return true
    }

    /// Only an explicit user action removes a picture; load/import failures preserve it.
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
