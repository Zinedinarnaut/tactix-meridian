import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(CTOSBrowser)
@testable import CTOSBrowser
#else
@testable import PhoneCoreHarness
#endif

@Suite("iPhone account profile pictures", .serialized)
@MainActor struct PhoneAvatarTests {
    @Test func encryptedAnimatedPictureRestoresOriginalFramesAndIsolatesAccounts() async throws {
        let fixture = try PhoneAvatarFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let animation = try PhoneAvatarFixture.image(type: .gif, frames: 2)
        let store = PhoneAvatarStore(vault: fixture.vault)
        try await store.setImage(animation, for: "account-a")
        #expect(store.image(for: "account-a")?.isAnimated == true)
        #expect(try store.originalData(for: "account-a") == animation)
        #expect(!store.hasImage(for: "account-b") && !store.hasImage(for: nil))
        let encryptedURL = try fixture.vault.recordURL(for: PhoneAvatarStore.recordKey(for: "account-a"))
        let encrypted = try Data(contentsOf: encryptedURL)
        #expect(encrypted.range(of: animation) == nil)
        #expect(!encryptedURL.lastPathComponent.contains("account-a"))
        let restored = PhoneAvatarStore(vault: EncryptedVault(directory: fixture.directory, keyStore: fixture.keys))
        await restored.load(for: "account-a")
        #expect(restored.image(for: "account-a")?.frames.count == 2)
        #expect(restored.image(for: "account-a")?.data == animation)
        let isolated = PhoneAvatarStore(vault: fixture.vault.scopedProfile(UUID()))
        await isolated.load(for: "account-a")
        #expect(!isolated.hasImage(for: "account-a"))
    }

    @Test(arguments: [UTType.gif.identifier, UTType.png.identifier])
    func animationTimingAndThumbnailBoundsSurviveDecode(_ identifier: String) throws {
        let data = try PhoneAvatarFixture.image(type: UTType(identifier)!, frames: 2)
        let decoded = try ProfileAvatarDecoder.decode(data)
        #expect(decoded.frames.count == 2 && decoded.isAnimated && decoded.data == data)
        #expect(abs(decoded.durations[0] - 0.12) < 0.025 && abs(decoded.durations[1] - 0.24) < 0.025)
        #expect(decoded.frames.allSatisfy { $0.width <= 256 && $0.height <= 256 })
        #expect(decoded.loopCount == 0)
    }

    @Test func remotePictureAndBannerUseExactCompareAndKeepOtherAccountData() async throws {
        let fixture = try PhoneAvatarFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatars = PhoneAvatarStore(vault: fixture.vault), banners = PhoneBannerStore(vault: fixture.vault)
        let adapter = PhoneProfileMediaAdapter(avatars: avatars, banners: banners)
        let picture = try PhoneAvatarFixture.image(type: .gif, frames: 2)
        let banner = try PhoneAvatarFixture.image(type: .jpeg)
        #expect(try await adapter.applyMedia(picture, kind: .avatar, userID: "account", ifCurrent: nil))
        #expect(try await adapter.applyMedia(banner, kind: .banner, userID: "account", ifCurrent: nil))
        #expect(try adapter.readMedia(.avatar, userID: "account") == picture)
        #expect(try adapter.readMedia(.banner, userID: "account") == banner)
        #expect(avatars.image(for: "account")?.isAnimated == true)
        #expect(banners.hasImage(for: "account"))
        let newest = try PhoneAvatarFixture.image(type: .png)
        try await avatars.setImage(newest, for: "account")
        #expect(!(try await adapter.applyMedia(picture, kind: .avatar, userID: "account", ifCurrent: picture)))
        #expect(try avatars.originalData(for: "account") == newest)
        #expect(!(try await adapter.applyMedia(nil, kind: .banner, userID: "account", ifCurrent: picture)))
        #expect(try banners.originalData(for: "account") == banner)
        #expect(try await adapter.applyMedia(nil, kind: .banner, userID: "account", ifCurrent: banner))
        #expect(try banners.originalData(for: "account") == nil)
        #expect(try avatars.originalData(for: "account") == newest)
        #expect(try await adapter.applyMedia(nil, kind: .avatar, userID: "account", ifCurrent: newest))
        #expect(try avatars.originalData(for: "account") == nil)
        #expect(try adapter.readMedia(.avatar, userID: "other-account") == nil)
    }

    @Test func invalidAndCancelledRemoteImagesKeepEncryptedBytesAndDisplayedPicture() async throws {
        let fixture = try PhoneAvatarFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatars = PhoneAvatarStore(vault: fixture.vault)
        let data = try PhoneAvatarFixture.image(type: .png)
        try await avatars.setImage(data, for: "account")
        let url = try fixture.vault.recordURL(for: PhoneAvatarStore.recordKey(for: "account"))
        let encrypted = try Data(contentsOf: url)
        let imageID = avatars.image(for: "account")?.id
        await #expect(throws: (any Error).self) {
            try await avatars.applySyncedImage(Data("invalid".utf8), for: "account", ifCurrent: data)
        }
        let replacement = try PhoneAvatarFixture.image(type: .jpeg)
        let cancelled = Task { try await avatars.applySyncedImage(replacement, for: "account", ifCurrent: data) }
        cancelled.cancel()
        #expect(!(try await cancelled.value))
        #expect(try Data(contentsOf: url) == encrypted && avatars.image(for: "account")?.id == imageID)
        await #expect(throws: (any Error).self) { try await avatars.setImage(Data(), for: "account") }
        #expect(try Data(contentsOf: url) == encrypted)
    }

    @Test func corruptedPictureIsPreservedAcrossReloadReplacementAndRemoteDeletion() async throws {
        let fixture = try PhoneAvatarFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatars = PhoneAvatarStore(vault: fixture.vault)
        let data = try PhoneAvatarFixture.image(type: .png)
        try await avatars.setImage(data, for: "account")
        let url = try fixture.vault.recordURL(for: PhoneAvatarStore.recordKey(for: "account"))
        var damaged = try Data(contentsOf: url); damaged[damaged.count - 1] ^= 1; try damaged.write(to: url)
        await avatars.load(for: "account", force: true)
        #expect(avatars.hasImage(for: "account") && avatars.errorMessage != nil)
        await #expect(throws: (any Error).self) { try await avatars.setImage(data, for: "account") }
        await #expect(throws: (any Error).self) { try await avatars.applySyncedImage(nil, for: "account", ifCurrent: data) }
        avatars.removeImage(for: "account")
        #expect(try Data(contentsOf: url) == damaged && avatars.hasImage(for: "account"))
    }

    @Test func playbackRequiresVisibleActiveUIAndRespectsAnimationPreferences() {
        #expect(PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: true, visible: true))
        #expect(!PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: 1, reduceMotion: false, playAnimatedImages: true, visible: true))
        #expect(!PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: true, playAnimatedImages: true, visible: true))
        #expect(!PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: false, visible: true))
        #expect(!PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: true, visible: false))
    }

    @Test func fileSelectionIsBoundedBeforeAnyPictureImport() throws {
        let fixture = try PhoneAvatarFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let url = fixture.directory.appendingPathComponent("selected.gif")
        let data = try PhoneAvatarFixture.image(type: .gif, frames: 2)
        try data.write(to: url)
        #expect(try PhoneAvatarImport.readFile(at: url) == data)
        #expect(throws: ProfileAvatarError.tooLarge) { try PhoneAvatarImport.readFile(at: url, maximumBytes: data.count - 1) }
        #expect(throws: ProfileAvatarError.fileAccess) { try PhoneAvatarImport.readFile(at: fixture.directory) }
    }
}

private enum PhoneAvatarFixture {
    @MainActor static func storage() throws -> (directory: URL, keys: MemoryVaultKeyStore, vault: EncryptedVault) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-phone-avatar-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory, keyStore: keys))
    }
    static func image(type: UTType, frames: Int = 1) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            let context = try #require(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: index == 0 ? 0.8 : 0.1, green: 0.2, blue: index == 0 ? 0.1 : 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            let image = try #require(context.makeImage())
            let delay = index == 0 ? 0.12 : 0.24
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay],
                kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
