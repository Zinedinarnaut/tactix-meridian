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

@Suite("iPhone profile banners", .serialized)
@MainActor struct PhoneBannerTests {
    @Test func encryptedBannerRestoresWithoutChangingPictureOrOtherAccounts() async throws {
        let fixture = try BannerFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let picture = Data("existing-picture-record".utf8)
        try fixture.vault.write(picture, key: "profile-avatar-fixture")
        let pictureURL = try fixture.vault.recordURL(for: "profile-avatar-fixture")
        let pictureBytes = try Data(contentsOf: pictureURL)
        let data = try BannerFixture.png(width: 96, height: 48)
        let store = PhoneBannerStore(vault: fixture.vault)
        try await store.setImage(data, for: "account-a")
        #expect(store.hasImage(for: "account-a"))
        #expect(!store.hasImage(for: "account-b") && !store.hasImage(for: nil))
        let url = try fixture.vault.recordURL(for: PhoneBannerStore.recordKey(for: "account-a"))
        let encrypted = try Data(contentsOf: url)
        #expect(encrypted.range(of: data) == nil)
        #expect(!String(decoding: encrypted, as: UTF8.self).contains("account-a"))
        let restored = PhoneBannerStore(vault: EncryptedVault(directory: fixture.directory, keyStore: fixture.keys))
        await restored.load(for: "account-a")
        #expect(restored.image(for: "account-a")?.cgImage.width == 96)
        restored.removeImage(for: "account-a")
        #expect(!restored.hasImage(for: "account-a"))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: pictureURL) == pictureBytes)
    }

    @Test func browserProfilesAndLocalAccountScopeKeepBannersSeparate() async throws {
        let fixture = try BannerFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let firstID = UUID(), secondID = UUID()
        let firstVault = fixture.vault.scopedProfile(firstID)
        let first = PhoneBannerStore(vault: firstVault)
        let second = PhoneBannerStore(vault: fixture.vault.scopedProfile(secondID))
        try await first.setImage(BannerFixture.png(width: 40, height: 20), for: "account")
        try await first.setImage(BannerFixture.png(width: 48, height: 24), for: nil)
        await second.load(for: "account")
        #expect(!second.hasImage(for: "account"))
        #expect(first.image(for: nil)?.cgImage.width == 48)
        #expect(first.image(for: "account")?.cgImage.width == 40)
        #expect(!PhoneBannerStore(vault: fixture.vault).hasImage(for: "account"))
        let reloaded = PhoneBannerStore(vault: fixture.vault.scopedProfile(firstID))
        await reloaded.load(for: "account")
        #expect(reloaded.image(for: "account")?.cgImage.width == 40)
    }

    @Test func failedAndCancelledChangesPreserveTheExistingBanner() async throws {
        let fixture = try BannerFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = PhoneBannerStore(vault: fixture.vault)
        try await store.setImage(BannerFixture.png(width: 40, height: 20), for: "account")
        let originalID = store.image(for: "account")?.id
        let url = try fixture.vault.recordURL(for: PhoneBannerStore.recordKey(for: "account"))
        let original = try Data(contentsOf: url)
        for invalid in [Data(), Data("invalid image".utf8), Data(repeating: 0, count: PhoneBannerLimits().maximumBytes + 1)] {
            do { try await store.setImage(invalid, for: "account"); Issue.record("Invalid image was accepted") }
            catch { #expect(store.errorMessage != nil) }
            #expect(store.image(for: "account")?.id == originalID)
            #expect(try Data(contentsOf: url) == original)
        }
        let replacement = try BannerFixture.png(width: 80, height: 40)
        let pending = Task { try await store.setImage(replacement, for: "account") }
        pending.cancel()
        do { try await pending.value; Issue.record("Cancelled image was stored") } catch {}
        #expect(store.image(for: "account")?.id == originalID)
        #expect(try Data(contentsOf: url) == original)
        #expect(!store.isImporting)
    }

    @Test func corruptedBannerCannotBeLoadedOverwrittenOrRemoved() async throws {
        let fixture = try BannerFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let image = try BannerFixture.png(width: 40, height: 20)
        let store = PhoneBannerStore(vault: fixture.vault)
        try await store.setImage(image, for: "account")
        let url = try fixture.vault.recordURL(for: PhoneBannerStore.recordKey(for: "account"))
        var damaged = try Data(contentsOf: url)
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: url)
        let restored = PhoneBannerStore(vault: EncryptedVault(directory: fixture.directory, keyStore: fixture.keys))
        await restored.load(for: "account")
        #expect(!restored.hasImage(for: "account") && restored.errorMessage != nil)
        do { try await restored.setImage(image, for: "account"); Issue.record("Corrupt record was replaced") } catch {}
        restored.removeImage(for: "account")
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test func decoderBoundsThePresentationSurfaceAndRejectsUnboundedSourceDimensions() throws {
        let data = try BannerFixture.png(width: 1_800, height: 900)
        let decoded = try PhoneBannerDecoder.decode(data)
        #expect(decoded.cgImage.width == 1_400 && decoded.cgImage.height == 700)
        var limits = PhoneBannerLimits(); limits.maximumDimension = 1_000
        #expect(throws: PhoneBannerError.excessivePixels) { try PhoneBannerDecoder.decode(data, limits: limits) }
        limits.maximumDimension = 2_000; limits.maximumSourcePixels = 1_000_000
        #expect(throws: PhoneBannerError.excessivePixels) { try PhoneBannerDecoder.decode(data, limits: limits) }
        #expect(throws: (any Error).self) { try PhoneBannerDecoder.decode(data.prefix(data.count / 2)) }
    }

    @Test func staticCoversReadTheFirstAnimationFrameAndRejectRecoveredTruncation() throws {
        let animation = try BannerFixture.image(width: 60, height: 30, type: .gif, frames: 2)
        #expect(try PhoneBannerDecoder.decode(animation).cgImage.width == 60)
        for type in [UTType.png, .jpeg, .gif] {
            let data = try BannerFixture.image(width: 60, height: 30, type: type)
            #expect(try PhoneBannerDecoder.decode(data).cgImage.width == 60)
            for missing in [1, 2, 4, 12] {
                #expect(throws: PhoneBannerError.invalidImage) { try PhoneBannerDecoder.decode(data.dropLast(missing)) }
            }
            if type == .gif {
                let forgedEnd = Data(data.dropLast(12)) + Data([0x3b])
                #expect(throws: PhoneBannerError.invalidImage) { try PhoneBannerDecoder.decode(forgedEnd) }
            }
        }
        var limits = PhoneBannerLimits(); limits.maximumFrames = 1
        #expect(throws: PhoneBannerError.tooManyFrames) { try PhoneBannerDecoder.decode(animation, limits: limits) }
    }

    @Test func fileSelectionRejectsOversizedFilesBeforeReadingTheirContents() throws {
        let fixture = try BannerFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let url = fixture.directory.appendingPathComponent("selected.png")
        let data = try BannerFixture.png(width: 40, height: 20)
        try data.write(to: url)
        #expect(try PhoneBannerDecoder.readFile(at: url) == data)
        var limits = PhoneBannerLimits(); limits.maximumBytes = data.count - 1
        #expect(throws: PhoneBannerError.tooLarge) { try PhoneBannerDecoder.readFile(at: url, limits: limits) }
        #expect(throws: PhoneBannerError.fileAccess) { try PhoneBannerDecoder.readFile(at: fixture.directory) }
    }
}

private enum BannerFixture {
    @MainActor static func storage() throws -> (directory: URL, keys: MemoryVaultKeyStore, vault: EncryptedVault) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-banner-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory, keyStore: keys))
    }
    static func png(width: Int, height: Int) throws -> Data { try image(width: width, height: height) }
    static func image(width: Int, height: Int, type: UTType = .png, frames: Int = 1) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
        for _ in 0..<frames { CGImageDestinationAddImage(destination, image, nil) }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
