import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Atlas

@Suite("Mac profile media sync adapter", .serialized)
@MainActor struct MacProfileMediaAdapterTests {
    @Test func remoteAssetsKeepAnimatedAvatarAndBannerDistinctInEncryptedStorage() async throws {
        let fixture = try MediaFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatar = try MediaFixture.image(type: .gif, frames: 2), banner = try MediaFixture.image(type: .png)
        #expect(try fixture.adapter.readMedia(.avatar, userID: "account-a") == nil)
        #expect(try await fixture.adapter.applyMedia(avatar, kind: .avatar, userID: "account-a", ifCurrent: nil))
        #expect(try await fixture.adapter.applyMedia(banner, kind: .banner, userID: "account-a", ifCurrent: nil))
        #expect(fixture.avatars.isAnimated(for: "account-a"))
        #expect(fixture.banners.image(for: "account-a")?.data == banner)
        #expect(try fixture.adapter.readMedia(.avatar, userID: "account-a") == avatar)
        #expect(try fixture.adapter.readMedia(.banner, userID: "account-a") == banner)
        #expect(try fixture.adapter.readMedia(.avatar, userID: "account-b") == nil)
        let reopenedAvatar = ProfileAvatarStore(vault: fixture.vault), reopenedBanner = ProfileBannerStore(vault: fixture.vault)
        await reopenedAvatar.load(for: "account-a"); await reopenedBanner.load(for: "account-a")
        #expect(reopenedAvatar.image(for: "account-a")?.data == avatar && reopenedAvatar.isAnimated(for: "account-a"))
        #expect(reopenedBanner.image(for: "account-a")?.data == banner)
    }

    @Test func staleRemoteUpdateAndDeleteCannotReplaceNewerUserImages() async throws {
        let fixture = try MediaFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = try MediaFixture.image(type: .png), newer = try MediaFixture.image(type: .jpeg), remote = try MediaFixture.image(type: .gif)
        for kind in [ProfileMediaKind.avatar, .banner] {
            #expect(try await fixture.adapter.applyMedia(first, kind: kind, userID: "account-a", ifCurrent: nil))
            if kind == .avatar { try await fixture.avatars.setImage(newer, for: "account-a") }
            else { try await fixture.banners.setImage(newer, for: "account-a") }
            let staleUpdateApplied = try await fixture.adapter.applyMedia(remote, kind: kind, userID: "account-a", ifCurrent: first)
            let staleDeletionApplied = try await fixture.adapter.applyMedia(nil, kind: kind, userID: "account-a", ifCurrent: first)
            #expect(!staleUpdateApplied && !staleDeletionApplied)
            #expect(try fixture.adapter.readMedia(kind, userID: "account-a") == newer)
            #expect(try await fixture.adapter.applyMedia(nil, kind: kind, userID: "account-a", ifCurrent: newer))
            #expect(try fixture.adapter.readMedia(kind, userID: "account-a") == nil)
        }
        #expect(!fixture.avatars.hasImage(for: "account-a") && !fixture.banners.hasImage(for: "account-a"))
    }

    @Test func invalidRemoteImagesAndInvalidStoredScopePreserveOriginalRecords() async throws {
        let fixture = try MediaFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let original = try MediaFixture.image(type: .png)
        try await fixture.avatars.setImage(original, for: "account-a")
        try await fixture.banners.setImage(original, for: "account-a")
        for kind in [ProfileMediaKind.avatar, .banner] {
            let key = kind == .avatar ? ProfileAvatarStore.recordKey(for: "account-a") : ProfileBannerStore.recordKey(for: "account-a")
            let url = try fixture.vault.recordURL(for: key), before = try Data(contentsOf: fixture.vault.recordURL(for: key))
            await #expect(throws: (any Error).self) {
                try await fixture.adapter.applyMedia(Data("bad image".utf8), kind: kind, userID: "account-a", ifCurrent: original)
            }
            #expect(try Data(contentsOf: url) == before)
            #expect(try fixture.adapter.readMedia(kind, userID: "account-a") == original)
        }
        try fixture.vault.write(ProfileAvatarRecord(version: 1, scope: "household:another-account", imageData: original, updatedAt: Date()), key: ProfileAvatarStore.recordKey(for: "account-a"))
        #expect(throws: ProfileAvatarError.invalidImage) { try fixture.adapter.readMedia(.avatar, userID: "account-a") }
        try fixture.vault.write(ProfileBannerRecord(version: 2, scope: ProfileBannerStore.scope(for: "account-a"), imageData: original, updatedAt: Date()), key: ProfileBannerStore.recordKey(for: "account-a"))
        #expect(throws: ProfileBannerError.invalidImage) { try fixture.adapter.readMedia(.banner, userID: "account-a") }
        #expect(fixture.avatars.image(for: "account-a")?.data == original && fixture.banners.image(for: "account-a")?.data == original)
    }

    @Test func lockedRecordsCannotBeMistakenForDeletedMedia() async throws {
        let fixture = try MediaFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let data = try MediaFixture.image(type: .png)
        try await fixture.avatars.setImage(data, for: "account-a")
        try await fixture.banners.setImage(data, for: "account-a")
        fixture.keys.isLocked = true
        let lockedVault = EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys)
        let locked = MacProfileMediaAdapter(avatars: ProfileAvatarStore(vault: lockedVault), banners: ProfileBannerStore(vault: lockedVault))
        for kind in ProfileMediaKind.allCases {
            #expect(throws: (any Error).self) { try locked.readMedia(kind, userID: "account-a") }
            await #expect(throws: (any Error).self) { try await locked.applyMedia(nil, kind: kind, userID: "account-a", ifCurrent: data) }
        }
        #expect(fixture.keys.creationCount == 1)
    }
}

private enum MediaFixture {
    struct Failure: Error {}
    @MainActor static func make() throws -> (directory: URL, keys: MemoryVaultKeyStore, vault: EncryptedVault, avatars: ProfileAvatarStore, banners: ProfileBannerStore, adapter: MacProfileMediaAdapter) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-media-adapter-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let keyedVault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys)
        let avatars = ProfileAvatarStore(vault: keyedVault), banners = ProfileBannerStore(vault: keyedVault)
        return (directory, keys, keyedVault, avatars, banners, MacProfileMediaAdapter(avatars: avatars, banners: banners))
    }
    static func image(type: UTType, frames: Int = 1) throws -> Data {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, frames, nil),
              let context = CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 48,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure() }
        for index in 0..<frames {
            context.setFillColor(index == 0 ? NSColor.red.cgColor : NSColor.blue.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
            guard let image = context.makeImage() else { throw Failure() }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.12]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw Failure() }
        return bytes as Data
    }
}
