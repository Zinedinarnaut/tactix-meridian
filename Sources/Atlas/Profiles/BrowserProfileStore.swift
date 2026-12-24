import Foundation
import Observation

private struct BrowserProfileRegistry: Codable {
    var version = 1
    var profiles: [BrowserProfile]
    var selectedProfileID: UUID
}

@MainActor @Observable final class BrowserProfileStore {
    static let shared = BrowserProfileStore()
    private(set) var profiles: [BrowserProfile] = [.legacy]
    private(set) var selectedProfileID = BrowserProfile.legacyID
    private(set) var isLoaded = false
    private(set) var errorMessage: String?
    var selectedProfile: BrowserProfile { profile(for: selectedProfileID) ?? .legacy }
    @ObservationIgnored private let vault: EncryptedVault
    init(vault: EncryptedVault? = nil) { self.vault = vault ?? .shared; reload() }
    func profile(for id: UUID) -> BrowserProfile? { profiles.first { $0.id == id } }
    func reload() {
        do {
            if let saved = try vault.read(BrowserProfileRegistry.self, key: "browser-profile-registry-v1") {
                guard saved.version == 1, (1...20).contains(saved.profiles.count),
                      Set(saved.profiles.map(\.id)).count == saved.profiles.count,
                      saved.profiles.contains(where: \.isLegacyDefault), saved.profiles.contains(where: { $0.id == saved.selectedProfileID }) else { throw BrowserProfileError.invalidRegistry }
                for profile in saved.profiles { try profile.validate() }
                profiles = saved.profiles; selectedProfileID = saved.selectedProfileID
            } else {
                try commit(profiles: [.legacy], selected: BrowserProfile.legacyID)
            }
            isLoaded = true; errorMessage = nil
        } catch { isLoaded = false; errorMessage = error.localizedDescription }
    }
    func select(_ id: UUID) throws {
        guard isLoaded else { throw BrowserProfileError.storageLocked }
        guard profile(for: id) != nil else { throw BrowserProfileError.missingProfile }
        try commit(profiles: profiles, selected: id)
    }
    @discardableResult func create(name: String, icon: String = "person.crop.circle", accent: BrowserProfileAccent = .mint) throws -> BrowserProfile {
        guard isLoaded else { throw BrowserProfileError.storageLocked }
        guard profiles.count < 20 else { throw BrowserProfileError.maximumProfiles }
        let profile = BrowserProfile(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), icon: icon, accent: accent)
        try profile.validate(); try commit(profiles: profiles + [profile], selected: selectedProfileID)
        return profile
    }
    func update(id: UUID, name: String, icon: String, accent: BrowserProfileAccent) throws {
        guard isLoaded else { throw BrowserProfileError.storageLocked }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw BrowserProfileError.missingProfile }
        let profile = BrowserProfile(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), icon: icon, accent: accent)
        try profile.validate(); var updated = profiles; updated[index] = profile
        try commit(profiles: updated, selected: selectedProfileID)
    }
    private func commit(profiles: [BrowserProfile], selected: UUID) throws {
        try vault.write(BrowserProfileRegistry(profiles: profiles, selectedProfileID: selected), key: "browser-profile-registry-v1")
        self.profiles = profiles; selectedProfileID = selected; errorMessage = nil
    }
}
