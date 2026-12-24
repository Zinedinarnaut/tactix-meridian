import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Atlas

@Suite("Encrypted profile banners", .serialized)
struct ProfileBannerTests {
    @Test func coverThumbnailsRetainWideDetailAndApplyOrientation() throws {
        for type in [UTType.png, .jpeg, .heic] {
            let data = try BannerFixture.image(type: type, width: 2_800, height: 800)
            let banner = try ProfileBannerDecoder.decode(data)
            #expect(banner.data == data && banner.width == 2_800 && banner.height == 800)
            #expect(banner.cgImage.width == 1_400 && banner.cgImage.height == 400)
        }
        let rotated = try BannerFixture.image(type: .jpeg, width: 2_800, height: 800, orientation: 6)
        let banner = try ProfileBannerDecoder.decode(rotated)
        #expect(banner.cgImage.width == 400 && banner.cgImage.height == 1_400)
    }

    @Test(arguments: [UTType.gif.identifier, UTType.png.identifier])
    func animatedSourcesProduceOneStaticFirstFrame(_ identifier: String) throws {
        let type = UTType(identifier)!
        let animated = try BannerFixture.image(type: type, frames: 2)
        let still = try BannerFixture.image(type: type)
        let cover = try ProfileBannerDecoder.decode(animated)
        #expect(cover.data == animated)
        #expect(try BannerFixture.firstPixel(cover.cgImage) == BannerFixture.firstPixel(ProfileBannerDecoder.decode(still).cgImage))
    }

    @Test func invalidTypesTruncationAndSourceBudgetsAreRejectedBeforeRendering() throws {
        for data in [Data(), Data("not an image".utf8), Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)] {
            #expect(throws: (any Error).self) { try ProfileBannerDecoder.decode(data) }
        }
        let data = try BannerFixture.image(type: .png, width: 24, height: 24)
        #expect(throws: (any Error).self) { try ProfileBannerDecoder.decode(Data(data.prefix(30))) }
        var limits = ProfileBannerLimits(); limits.maximumBytes = data.count - 1
        #expect(throws: ProfileBannerError.tooLarge) { try ProfileBannerDecoder.decode(data, limits: limits) }
        limits = .init(); limits.maximumDimension = 16
        #expect(throws: ProfileBannerError.tooLarge) { try ProfileBannerDecoder.decode(data, limits: limits) }
        limits = .init(); limits.maximumSourcePixels = 500
        #expect(throws: ProfileBannerError.excessivePixels) { try ProfileBannerDecoder.decode(data, limits: limits) }
        let gif = try BannerFixture.image(type: .gif, frames: 2)
        limits = .init(); limits.maximumFrames = 1
        #expect(throws: ProfileBannerError.tooManyFrames) { try ProfileBannerDecoder.decode(gif, limits: limits) }
        var largeCanvas = gif
        largeCanvas[6] = 24; largeCanvas[7] = 0; largeCanvas[8] = 24; largeCanvas[9] = 0
        limits = .init(); limits.maximumSourcePixels = 500
        #expect(throws: ProfileBannerError.excessivePixels) { try ProfileBannerDecoder.decode(largeCanvas, limits: limits) }
    }

    @Test func truncatedContainersRecoveredByImageIOAreRejected() throws {
        for type in [UTType.png, .gif, .jpeg] {
            let complete = try BannerFixture.image(type: type)
            // These retain enough pixels for ImageIO to render, but lose PNG IEND, GIF trailer, or JPEG EOI bytes.
            for removed in [1, 2, 4, 12] {
                #expect(throws: ProfileBannerError.invalidImage) {
                    try ProfileBannerDecoder.decode(Data(complete.dropLast(removed)))
                }
            }
        }
        // An incomplete GIF image-data block followed by a forged trailer is still incomplete.
        let gif = try BannerFixture.image(type: .gif)
        #expect(throws: ProfileBannerError.invalidImage) {
            try ProfileBannerDecoder.decode(Data(gif.dropLast(4)) + Data([0x3b]))
        }
    }

    @Test @MainActor func largeFileImportsAsASyncableCoverWithoutChangingTheSourceOrAvatar() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let banners = ProfileBannerStore(vault: fixture.vault)
        let avatars = ProfileAvatarStore(vault: fixture.vault)
        let adapter = MacProfileMediaAdapter(avatars: avatars, banners: banners)
        let original = try BannerFixture.image(type: .gif, frames: 2)
        try await avatars.setImage(original, for: "owner")
        let other = ProfileBannerStore(vault: fixture.vault.scopedProfile(UUID()))
        try await other.setImage(original, for: "owner")

        // Real pixel data crosses the old byte limit without relying on padding or trailing bytes.
        let source = try BannerFixture.image(type: .png, width: 2_400, height: 1_200, noise: true)
        let url = fixture.directory.appendingPathComponent("large.png")
        try source.write(to: url)
        try #require(source.count > 5 * 1_024 * 1_024)
        try await banners.importImage(at: url, for: "owner")
        let stored = try #require(try adapter.readMedia(.banner, userID: "owner"))
        #expect(!stored.isEmpty && stored.count <= 5 * 1_024 * 1_024)
        #expect(try Data(contentsOf: url) == source)
        #expect(try other.originalData(for: "owner") == original)
        #expect(throws: ProfileAvatarError.tooLarge) { try ProfileAvatarDecoder.decode(source) }
        #expect(try adapter.readMedia(.avatar, userID: "owner") == original)

        let reopened = ProfileBannerStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        await reopened.load(for: "owner")
        let cover = try #require(reopened.image(for: "owner"))
        #expect(cover.data == stored)
        #expect(cover.cgImage.width > 0 && abs(cover.cgImage.width - 2 * cover.cgImage.height) <= 1)
        let center = try #require(cover.cgImage.cropping(to: CGRect(
            x: cover.cgImage.width / 2, y: cover.cgImage.height / 2, width: 1, height: 1)))
        let corner = try #require(cover.cgImage.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(try BannerFixture.firstPixel(center)[3] == 0)
        #expect(try BannerFixture.firstPixel(corner)[3] == 255)
        let record = try fixture.vault.recordURL(for: ProfileBannerStore.recordKey(for: "owner"))
        #expect(try Data(contentsOf: record).range(of: stored) == nil)
    }

    @Test @MainActor func highResolutionPanoramaKeepsOrientationAndFitsExistingClients() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let banners = ProfileBannerStore(vault: fixture.vault)
        // The source crosses the old 24 MP and 8,192 pixel limits, but stays under 5 MiB.
        let source = try BannerFixture.image(type: .jpeg, width: 9_000, height: 2_800, orientation: 6)
        try #require(source.count < 5 * 1_024 * 1_024)
        try await banners.setImage(source, for: "owner")
        let stored = try #require(try banners.originalData(for: "owner"))
        var legacy = ProfileBannerLimits()
        legacy.maximumBytes = 5 * 1_024 * 1_024
        legacy.maximumDimension = 8_192
        legacy.maximumSourcePixels = 24_000_000
        let cover = try ProfileBannerDecoder.decode(stored, limits: legacy)
        #expect(cover.cgImage.height > cover.cgImage.width)
        #expect(abs(Double(cover.cgImage.width) / Double(cover.cgImage.height) - 2_800.0 / 9_000.0) < 0.01)
    }

    @Test @MainActor func newBannerCeilingsRejectOversizedSourcesAndPreserveLastGoodCover() async throws {
        let limits = ProfileBannerLimits()
        #expect(limits.maximumBytes == 100 * 1_024 * 1_024)
        #expect(limits.maximumDimension == 16_384)
        #expect(limits.maximumSourcePixels == 100_000_000)
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let banners = ProfileBannerStore(vault: fixture.vault)
        let small = try BannerFixture.image(type: .png)
        try await banners.setImage(small, for: nil)
        // Use a sparse file and a logical GIF canvas to avoid allocating a 100 MP bitmap.
        let url = fixture.directory.appendingPathComponent("oversize.png")
        try small.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(limits.maximumBytes + 1))
        try handle.close()
        await #expect(throws: ProfileBannerError.tooLarge) { try await banners.importImage(at: url, for: nil) }
        let wide = try BannerFixture.image(type: .png, width: limits.maximumDimension + 1, height: 8)
        await #expect(throws: ProfileBannerError.tooLarge) { try await banners.setImage(wide, for: nil) }
        var canvas = try BannerFixture.image(type: .gif)
        canvas.replaceSubrange(6..<10, with: [0x11, 0x27, 0x10, 0x27]) // 10,001 × 10,000
        await #expect(throws: ProfileBannerError.excessivePixels) { try await banners.setImage(canvas, for: nil) }
        #expect(try banners.originalData(for: nil) == small)
        #expect(banners.image(for: nil)?.data == small)
    }

    @Test @MainActor func accountRoundTripAndRemovalLeaveExistingAvatarBytesUntouched() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatar = ProfileAvatarStore(vault: fixture.vault)
        let avatarData = try BannerFixture.image(type: .gif, frames: 2)
        try await avatar.setImage(avatarData, for: "user-a")
        let avatarURL = try fixture.vault.recordURL(for: ProfileAvatarStore.recordKey(for: "user-a"))
        let avatarCiphertext = try Data(contentsOf: avatarURL)
        let store = ProfileBannerStore(vault: fixture.vault)
        let a = try BannerFixture.image(type: .png), b = try BannerFixture.image(type: .jpeg), local = try BannerFixture.image(type: .gif)
        try await store.setImage(a, for: "user-a")
        try await store.setImage(b, for: "user-b")
        try await store.setImage(local, for: nil)
        #expect(!store.hasImage(for: "user-c"))
        let reopened = ProfileBannerStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        for id: String? in ["user-a", "user-b", nil] { await reopened.load(for: id) }
        #expect(reopened.image(for: "user-a")?.data == a && reopened.image(for: "user-b")?.data == b)
        #expect(reopened.image(for: nil)?.data == local)
        let bannerURL = try fixture.vault.recordURL(for: ProfileBannerStore.recordKey(for: "user-a"))
        #expect(bannerURL != avatarURL && !bannerURL.lastPathComponent.contains("user-a"))
        let encrypted = try Data(contentsOf: bannerURL)
        #expect(encrypted.range(of: a) == nil)
        reopened.removeImage(for: "user-a")
        #expect(!reopened.hasImage(for: "user-a") && reopened.hasImage(for: "user-b") && reopened.hasImage(for: nil))
        #expect(!FileManager.default.fileExists(atPath: bannerURL.path))
        #expect(try Data(contentsOf: avatarURL) == avatarCiphertext)
        #expect(avatar.image(for: "user-a")?.data == avatarData && avatar.isAnimated(for: "user-a"))
        #expect(fixture.keys.creationCount == 1)
    }

    @Test @MainActor func browserProfilesRejectCopiedBannerCiphertext() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let aVault = fixture.vault.scopedProfile(UUID()), bVault = fixture.vault.scopedProfile(UUID())
        let a = ProfileBannerStore(vault: aVault), b = ProfileBannerStore(vault: bVault)
        let aData = try BannerFixture.image(type: .png), bData = try BannerFixture.image(type: .jpeg)
        try await a.setImage(aData, for: "same-account")
        try await b.setImage(bData, for: "same-account")
        #expect(a.image(for: "same-account")?.data == aData && b.image(for: "same-account")?.data == bData)
        let aURL = try aVault.recordURL(for: ProfileBannerStore.recordKey(for: "same-account"))
        let bURL = try bVault.recordURL(for: ProfileBannerStore.recordKey(for: "same-account"))
        let copied = try Data(contentsOf: aURL)
        try copied.write(to: bURL)
        await b.load(for: "same-account", force: true)
        #expect(b.image(for: "same-account")?.data == bData && b.errorMessage != nil)
        b.removeImage(for: "same-account")
        #expect(b.hasImage(for: "same-account"))
        #expect(try Data(contentsOf: bURL) == copied)
    }

    @Test @MainActor func failuresPreserveCurrentCoverAndDoNotReplaceUnreadableStorage() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileBannerStore(vault: fixture.vault)
        let original = try BannerFixture.image(type: .png)
        try await store.setImage(original, for: "user-a")
        let url = try fixture.vault.recordURL(for: ProfileBannerStore.recordKey(for: "user-a"))
        let before = try Data(contentsOf: url)
        await #expect(throws: (any Error).self) { try await store.setImage(Data("invalid".utf8), for: "user-a") }
        #expect(store.image(for: "user-a")?.data == original)
        #expect(try Data(contentsOf: url) == before)
        await #expect(throws: ProfileBannerError.fileAccess) {
            try await store.importImage(at: URL(string: "https://example.invalid/cover.png")!, for: "user-a")
        }
        await #expect(throws: ProfileBannerError.fileAccess) { try await store.importImage(at: fixture.directory, for: "user-a") }
        var damaged = before; damaged[damaged.count - 1] ^= 1
        try damaged.write(to: url)
        await store.load(for: "user-a", force: true)
        #expect(store.image(for: "user-a")?.data == original && store.errorMessage != nil)
        await #expect(throws: (any Error).self) { try await store.setImage(BannerFixture.image(type: .jpeg), for: "user-a") }
        store.removeImage(for: "user-a")
        #expect(store.image(for: "user-a")?.data == original)
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test @MainActor func recordScopeAndVersionAreValidatedWithoutChangingTheExistingCover() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileBannerStore(vault: fixture.vault)
        let original = try BannerFixture.image(type: .png), other = try BannerFixture.image(type: .jpeg)
        try await store.setImage(original, for: "user-a")
        for record in [ProfileBannerRecord(version: 2, scope: ProfileBannerStore.scope(for: "user-a"), imageData: other, updatedAt: Date()),
                       ProfileBannerRecord(version: 1, scope: ProfileBannerStore.scope(for: "user-b"), imageData: other, updatedAt: Date())] {
            try fixture.vault.write(record, key: ProfileBannerStore.recordKey(for: "user-a"))
            let url = try fixture.vault.recordURL(for: ProfileBannerStore.recordKey(for: "user-a"))
            let before = try Data(contentsOf: url)
            await store.load(for: "user-a", force: true)
            #expect(store.image(for: "user-a")?.data == original && store.errorMessage != nil)
            #expect(try Data(contentsOf: url) == before)
        }
    }

    @Test @MainActor func unlockRetriesKnownLocalScopeWithoutCreatingAnotherKey() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let data = try BannerFixture.image(type: .png)
        try await ProfileBannerStore(vault: fixture.vault).setImage(data, for: nil)
        fixture.keys.isLocked = true
        let reopenedVault = EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys)
        let reopened = ProfileBannerStore(vault: reopenedVault)
        await reopened.load(for: nil)
        #expect(!reopened.hasImage(for: nil) && reopened.errorMessage != nil)
        fixture.keys.isLocked = false
        try await reopenedVault.unlock()
        await reopened.reload()
        #expect(reopened.image(for: nil)?.data == data && reopened.errorMessage == nil)
        #expect(fixture.keys.creationCount == 1)
    }

    @Test @MainActor func cancelledImportCannotReplaceAnExistingCover() async throws {
        let fixture = try BannerFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileBannerStore(vault: fixture.vault)
        let data = try BannerFixture.image(type: .png), replacement = try BannerFixture.image(type: .jpeg)
        try await store.setImage(data, for: nil)
        let url = try fixture.vault.recordURL(for: ProfileBannerStore.recordKey(for: nil))
        let before = try Data(contentsOf: url)
        let task = Task { @MainActor in try await store.setImage(replacement, for: nil) }
        task.cancel()
        do { try await task.value; Issue.record("Cancelled import unexpectedly succeeded") }
        catch { #expect(error as? ProfileBannerError == .superseded) }
        #expect(store.image(for: nil)?.data == data)
        #expect(try Data(contentsOf: url) == before)
    }
}

private enum BannerFixture {
    struct Failure: Error {}
    static func image(type: UTType, frames: Int = 1, width: Int = 12, height: Int = 8, orientation: Int = 1, noise: Bool = false) throws -> Data {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, frames, nil),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure() }
        if frames > 1 {
            CGImageDestinationSetProperties(destination, [type == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary:
                [type == .gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        }
        for index in 0..<frames {
            if noise {
                // Reproducible opaque RGB noise with a transparent band through the center.
                guard let pixels = context.data?.assumingMemoryBound(to: UInt32.self) else { throw Failure() }
                var state: UInt32 = 0x12ab34cd
                for pixel in 0..<(width * height) {
                    state ^= state << 13
                    state ^= state >> 17
                    state ^= state << 5
                    pixels[pixel] = (state | 0xff).bigEndian
                }
                context.clear(CGRect(x: width * 3 / 8, y: 0, width: width / 4, height: height))
            } else {
                context.setFillColor(index == 0 ? NSColor.red.cgColor : NSColor.blue.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            guard let image = context.makeImage() else { throw Failure() }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation,
                type == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary:
                    [type == .gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime: 0.12]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw Failure() }
        return bytes as Data
    }
    static func firstPixel(_ image: CGImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1)); return true
        }
        guard drawn else { throw Failure() }; return pixel
    }
    @MainActor static func vault() throws -> (directory: URL, keys: MemoryVaultKeyStore, vault: EncryptedVault) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-banner-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys))
    }
}
