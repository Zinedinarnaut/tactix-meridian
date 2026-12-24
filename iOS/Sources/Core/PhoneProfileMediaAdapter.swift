import Foundation

@MainActor final class PhoneProfileMediaAdapter: ProfileMediaLibrary {
    let avatars: PhoneAvatarStore
    let banners: PhoneBannerStore
    init(avatars: PhoneAvatarStore, banners: PhoneBannerStore) { self.avatars = avatars; self.banners = banners }
    func readMedia(_ kind: ProfileMediaKind, userID: String) throws -> Data? {
        switch kind {
        case .avatar: try avatars.originalData(for: userID)
        case .banner: try banners.originalData(for: userID)
        case .decoration: try avatars.decorations.originalData(for: userID)
        }
    }
    func applyMedia(_ data: Data?, kind: ProfileMediaKind, userID: String, ifCurrent expected: Data?) async throws -> Bool {
        switch kind {
        case .avatar: try await avatars.applySyncedImage(data, for: userID, ifCurrent: expected)
        case .banner: try await banners.applySyncedImage(data, for: userID, ifCurrent: expected)
        case .decoration: try await avatars.decorations.applySyncedSelection(data, for: userID, ifCurrent: expected)
        }
    }
}
