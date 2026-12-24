import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Atlas

@Suite("Encrypted local profile avatars", .serialized)
struct ProfileAvatarTests {
    @Test func realStillFormatsDecodeAndDownsampleWithoutChangingOriginalBytes() throws {
        for type in [UTType.png, .jpeg, .heic] {
            let data = try AvatarFixture.image(type: type, width: 320, height: 180)
            let avatar = try ProfileAvatarDecoder.decode(data)
            #expect(avatar.data == data)
            #expect(avatar.width == 320 && avatar.height == 180)
            #expect(avatar.frames.count == 1 && !avatar.isAnimated)
            #expect(avatar.frames[0].width <= 256 && avatar.frames[0].height <= 256)
        }
    }

    @Test(arguments: [UTType.gif.identifier, UTType.png.identifier])
    func realGIFAndAPNGPreserveFramesTimingAndOriginalData(_ identifier: String) throws {
        let data = try AvatarFixture.image(type: UTType(identifier)!, frames: 2)
        let decoded = try ProfileAvatarDecoder.decode(data)
        #expect(decoded.data == data)
        #expect(decoded.frames.count == 2 && decoded.isAnimated)
        #expect(abs(decoded.durations[0] - 0.12) < 0.025)
        #expect(abs(decoded.durations[1] - 0.24) < 0.025)
        #expect(decoded.loopCount == 0)
        // A representative decoded pixel differs between frames.
        let first = try AvatarFixture.firstPixel(decoded.frames[0])
        let second = try AvatarFixture.firstPixel(decoded.frames[1])
        #expect(first != second)
    }

    @Test func unsupportedCorruptAndTruncatedImagesFailValidation() throws {
        for data in [Data("<svg xmlns='http://www.w3.org/2000/svg'><rect/></svg>".utf8), Data("not an image".utf8)] {
            #expect(throws: (any Error).self) { try ProfileAvatarDecoder.decode(data) }
        }
        let png = try AvatarFixture.image(type: .png)
        #expect(throws: (any Error).self) { try ProfileAvatarDecoder.decode(Data(png.prefix(30))) }
    }

    @Test func byteDimensionFrameAndDecodedPixelBudgetsAreEnforced() throws {
        let png = try AvatarFixture.image(type: .png, width: 24, height: 24)
        var limits = ProfileAvatarLimits()
        limits.maximumBytes = png.count - 1
        #expect(throws: ProfileAvatarError.tooLarge) { try ProfileAvatarDecoder.decode(png, limits: limits) }
        limits = .init(); limits.maximumDimension = 16
        #expect(throws: ProfileAvatarError.tooLarge) { try ProfileAvatarDecoder.decode(png, limits: limits) }
        let gif = try AvatarFixture.image(type: .gif, frames: 2, width: 24, height: 24)
        limits = .init(); limits.maximumFrames = 1
        #expect(throws: ProfileAvatarError.tooManyFrames) { try ProfileAvatarDecoder.decode(gif, limits: limits) }
        limits = .init(); limits.maximumDecodedPixels = 1_000
        #expect(throws: ProfileAvatarError.excessivePixels) { try ProfileAvatarDecoder.decode(gif, limits: limits) }
        // A GIF logical canvas can exceed each encoded delta frame's dimensions.
        var smallFramesLargeCanvas = try AvatarFixture.image(type: .gif, frames: 2)
        smallFramesLargeCanvas[6] = 24; smallFramesLargeCanvas[7] = 0
        smallFramesLargeCanvas[8] = 24; smallFramesLargeCanvas[9] = 0
        let expanded = try ProfileAvatarDecoder.decode(smallFramesLargeCanvas)
        #expect(expanded.width == 24 && expanded.height == 24)
        #expect(throws: ProfileAvatarError.excessivePixels) { try ProfileAvatarDecoder.decode(smallFramesLargeCanvas, limits: limits) }
    }

    @Test @MainActor func encryptedRoundTripIsolatesHouseholdAccountsAndLocalProfile() async throws {
        let fixture = try AvatarFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileAvatarStore(vault: fixture.vault)
        let alice = try AvatarFixture.image(type: .png)
        let bob = try AvatarFixture.image(type: .gif, frames: 2)
        let local = try AvatarFixture.image(type: .jpeg)
        try await store.setImage(alice, for: "user-a")
        try await store.setImage(bob, for: "user-b")
        try await store.setImage(local, for: nil)
        #expect(store.image(for: "user-a")?.data == alice)
        #expect(store.isAnimated(for: "user-b") && !store.isAnimated(for: nil))
        #expect(!store.hasImage(for: "user-c"))
        let files = try FileManager.default.contentsOfDirectory(at: fixture.vault.directory, includingPropertiesForKeys: nil)
        #expect(files.count == 3)
        for file in files {
            #expect(file.pathExtension == "ctvault" && !file.lastPathComponent.contains("user-"))
            let encrypted = try Data(contentsOf: file)
            #expect(encrypted.range(of: alice) == nil && encrypted.range(of: bob) == nil && encrypted.range(of: local) == nil)
        }
        let reopened = ProfileAvatarStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        for id: String? in ["user-a", "user-b", nil] { await reopened.load(for: id) }
        #expect(reopened.image(for: "user-a")?.data == alice)
        #expect(reopened.image(for: "user-b")?.data == bob)
        #expect(reopened.image(for: nil)?.data == local)
        reopened.removeImage(for: "user-a")
        #expect(!reopened.hasImage(for: "user-a") && reopened.hasImage(for: "user-b") && reopened.hasImage(for: nil))
        #expect(!FileManager.default.fileExists(atPath: try fixture.vault.recordURL(for: ProfileAvatarStore.recordKey(for: "user-a")).path))
        #expect(fixture.keys.creationCount == 1)
    }

    @Test @MainActor func invalidImportAndCorruptReloadKeepExistingAvatarAndEncryptedFile() async throws {
        let fixture = try AvatarFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileAvatarStore(vault: fixture.vault)
        let image = try AvatarFixture.image(type: .png)
        try await store.setImage(image, for: "user-a")
        let url = try fixture.vault.recordURL(for: ProfileAvatarStore.recordKey(for: "user-a"))
        let before = try Data(contentsOf: url)
        await #expect(throws: (any Error).self) { try await store.setImage(Data("bad image".utf8), for: "user-a") }
        #expect(store.image(for: "user-a")?.data == image)
        #expect(try Data(contentsOf: url) == before)
        var damaged = before; damaged[damaged.count - 1] ^= 1; try damaged.write(to: url)
        await store.load(for: "user-a", force: true)
        #expect(store.image(for: "user-a")?.data == image && store.errorMessage != nil)
        #expect(try Data(contentsOf: url) == damaged)
        store.removeImage(for: "user-a")
        #expect(store.hasImage(for: "user-a"))
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test @MainActor func lockedVaultReloadsAfterExistingUnlockWithoutResettingKey() async throws {
        let fixture = try AvatarFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let image = try AvatarFixture.image(type: .png)
        let initial = ProfileAvatarStore(vault: fixture.vault)
        try await initial.setImage(image, for: nil)
        fixture.keys.isLocked = true
        let reopenedVault = EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys)
        let store = ProfileAvatarStore(vault: reopenedVault)
        await store.load(for: nil)
        #expect(!store.hasImage(for: nil) && store.errorMessage != nil && reopenedVault.state == .locked)
        fixture.keys.isLocked = false
        try await reopenedVault.unlock()
        await store.reload()
        #expect(store.image(for: nil)?.data == image && store.errorMessage == nil)
        #expect(fixture.keys.creationCount == 1)
    }

    @Test @MainActor func accountRecordCannotBeSwappedAndRemoteURLIsNeverFetched() async throws {
        let fixture = try AvatarFixture.vault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = ProfileAvatarStore(vault: fixture.vault)
        try await store.setImage(AvatarFixture.image(type: .png), for: "user-a")
        let alice = try fixture.vault.recordURL(for: ProfileAvatarStore.recordKey(for: "user-a"))
        let bob = try fixture.vault.recordURL(for: ProfileAvatarStore.recordKey(for: "user-b"))
        try Data(contentsOf: alice).write(to: bob)
        await store.load(for: "user-b")
        #expect(!store.hasImage(for: "user-b") && store.hasImage(for: "user-a"))
        await #expect(throws: ProfileAvatarError.fileAccess) {
            try await store.importImage(at: URL(string: "https://example.invalid/avatar.png")!, for: "user-a")
        }
    }

    @Test func animationPolicyUsesStaticFrameWhenHiddenOrMotionIsRestricted() {
        #expect(ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: true, visible: true))
        #expect(!ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: true, playAnimatedImages: true, visible: true))
        #expect(!ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: false, visible: true))
        #expect(!ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: 2, reduceMotion: false, playAnimatedImages: true, visible: false))
        #expect(!ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: 1, reduceMotion: false, playAnimatedImages: true, visible: true))
    }
}

private enum AvatarFixture {
    struct Failure: Error {}
    static func image(type: UTType, frames: Int = 1, width: Int = 12, height: Int = 8) throws -> Data {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, frames, nil),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure() }
        if frames > 1 {
            CGImageDestinationSetProperties(destination, [type == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary:
                [type == .gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        }
        for index in 0..<frames {
            context.setFillColor(index % 2 == 0 ? NSColor.red.cgColor : NSColor.blue.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = context.makeImage() else { throw Failure() }
            let dictionary = type == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
            let delay = type == .gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime
            CGImageDestinationAddImage(destination, image, [dictionary: [delay: index == 0 ? 0.12 : 0.24]] as CFDictionary)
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-avatar-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys))
    }
}
