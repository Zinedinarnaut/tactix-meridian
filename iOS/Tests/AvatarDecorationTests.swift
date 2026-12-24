import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(Atlas)
@testable import Atlas
private typealias DecorationAvatarFixtureStore = ProfileAvatarStore
#elseif canImport(CTOSBrowser)
@testable import CTOSBrowser
private typealias DecorationAvatarFixtureStore = PhoneAvatarStore
#else
@testable import PhoneCoreHarness
private typealias DecorationAvatarFixtureStore = PhoneAvatarStore
#endif

@Suite("Account avatar decorations", .serialized)
@MainActor struct AvatarDecorationTests {
    @Test func canonicalSelectionPreservesSafeFutureIDsAndRejectsMalformedMetadata() throws {
        let data = try AvatarDecorationSelection(id: "future_decoration_2027").encoded()
        #expect(String(decoding: data, as: UTF8.self) == "{\"id\":\"future_decoration_2027\",\"version\":1}")
        #expect(try AvatarDecorationSelection.decode(data).id == "future_decoration_2027")
        for json in ["{}", "{\"version\":2,\"id\":\"pink_headset\"}", "{\"version\":1,\"id\":\"../other\"}",
                     "{\"version\":1,\"id\":null}", "{\"version\":1,\"id\":\"pink_headset\",\"url\":\"https://example.invalid\"}"] {
            #expect(throws: (any Error).self) { try AvatarDecorationSelection.decode(Data(json.utf8)) }
        }
        #expect(throws: (any Error).self) { try AvatarDecorationSelection.decode(Data(repeating: 32, count: 1_025)) }
    }

    @Test func selectionsAreEncryptedAndIsolatedByAccountAndBrowserProfile() async throws {
        let fixture = makeVault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = AvatarDecorationStore(vault: fixture.vault)
        try store.setSelection("pink_headset", for: "account-a")
        try store.setSelection("future_decoration_2027", for: "account-b")
        try store.setSelection("snowfall", for: nil)
        #expect(store.selectedID(for: "account-a") == "pink_headset")
        #expect(store.selectedID(for: "account-b") == "future_decoration_2027" && store.selectedID(for: nil) == "snowfall")
        #expect(store.selectedID(for: "unknown") == nil)
        let url = try fixture.vault.recordURL(for: AvatarDecorationStore.recordKey(for: "account-a"))
        #expect(try Data(contentsOf: url).range(of: Data("pink_headset".utf8)) == nil)
        let reopened = AvatarDecorationStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        for user: String? in ["account-a", "account-b", nil] { await reopened.load(for: user) }
        #expect(reopened.selectedID(for: "account-b") == "future_decoration_2027")
        let scoped = AvatarDecorationStore(vault: fixture.vault.scopedProfile(UUID()))
        #expect(try scoped.originalData(for: "account-a") == nil)
        try scoped.setSelection("the_mark", for: "account-a")
        #expect(store.selectedID(for: "account-a") == "pink_headset")
        #expect(scoped.selectedID(for: "account-a") == "the_mark")
    }

    @Test func decorationChangesNeverFlattenOrRewriteAnAnimatedAvatar() async throws {
        let fixture = makeVault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let avatars = DecorationAvatarFixtureStore(vault: fixture.vault)
        let image = try imageData(frames: 2)
        try await avatars.setImage(image, for: "account-a")
        let url = try fixture.vault.recordURL(for: DecorationAvatarFixtureStore.recordKey(for: "account-a"))
        let original = try Data(contentsOf: url)
        try avatars.decorations.setSelection("pink_headset", for: "account-a")
        let selection = try avatars.decorations.originalData(for: "account-a")
        #expect(try await avatars.decorations.applySyncedSelection(nil, for: "account-a", ifCurrent: selection))
        #expect(try Data(contentsOf: url) == original)
        #expect(try avatars.originalData(for: "account-a") == image)
        #expect(avatars.image(for: "account-a")?.frames.count == 2)
    }

    @Test func remoteChoicesRespectEditingLeasesAndCompareTheCurrentSelection() async throws {
        let fixture = makeVault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = AvatarDecorationStore(vault: fixture.vault)
        try store.setSelection("pink_headset", for: "account-a")
        let original = try store.originalData(for: "account-a")
        let remote = try AvatarDecorationSelection(id: "future_decoration").encoded()
        let lease = store.beginEditing(for: "account-a")
        let refused = try await store.applySyncedSelection(remote, for: "account-a", ifCurrent: original)
        #expect(!refused && store.selectedID(for: "account-a") == "pink_headset")
        store.endEditing(lease)
        #expect(try await store.applySyncedSelection(remote, for: "account-a", ifCurrent: original))
        try store.setSelection("snowfall", for: "account-a")
        let staleDelete = try await store.applySyncedSelection(nil, for: "account-a", ifCurrent: remote)
        #expect(!staleDelete && store.selectedID(for: "account-a") == "snowfall")
        #expect(try await store.applySyncedSelection(nil, for: "account-a", ifCurrent: store.originalData(for: "account-a")))
        #expect(store.selectedID(for: "account-a") == nil)
    }

    @Test func malformedRemoteDataAndCorruptRecordsPreserveTheExistingChoice() async throws {
        let fixture = makeVault()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = AvatarDecorationStore(vault: fixture.vault)
        try store.setSelection("pink_headset", for: "account-a")
        let url = try fixture.vault.recordURL(for: AvatarDecorationStore.recordKey(for: "account-a"))
        let before = try Data(contentsOf: url), expected = try store.originalData(for: "account-a")
        await #expect(throws: (any Error).self) { try await store.applySyncedSelection(Data("bad".utf8), for: "account-a", ifCurrent: expected) }
        #expect(try Data(contentsOf: url) == before)
        var damaged = before; damaged[damaged.count - 1] ^= 1
        try damaged.write(to: url)
        await store.load(for: "account-a", force: true)
        #expect(store.selectedID(for: "account-a") == "pink_headset" && store.errorMessage != nil)
        #expect(throws: (any Error).self) { try store.setSelection(nil, for: "account-a") }
        #expect(try Data(contentsOf: url) == damaged)
    }

    @Test func selectedAssetRequiresExactHashAndPreservesAnimationTiming() throws {
        let data = try imageData(frames: 2)
        let entry = AvatarDecorationEntry(id: "fixture", title: "Fixture", byteCount: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), width: 16, height: 16,
            frameCount: 2, animated: true, previewFilename: "Previews/fixture.png")
        let image = try AvatarDecorationDecoder.decode(data, entry: entry)
        #expect(image.frames.count == 2 && image.frames.allSatisfy { $0.width <= 192 && $0.height <= 192 })
        #expect(abs(image.durations[0] - 1.0 / 60) < 0.005)
        var changed = data; changed[changed.count - 1] ^= 1
        #expect(throws: (any Error).self) { try AvatarDecorationDecoder.decode(changed, entry: entry) }
        #expect(throws: (any Error).self) { try AvatarDecorationDecoder.decode(Data(data.dropLast()), entry: entry) }
    }

    private func makeVault() -> (directory: URL, keys: MemoryVaultKeyStore, vault: EncryptedVault) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-decoration-fixture-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        return (directory, keys, EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys))
    }
    private func imageData(frames: Int) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, frames, nil))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            context.setFillColor(CGColor(red: index == 0 ? 1 : 0, green: 0, blue: index == 0 ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            let image = try #require(context.makeImage())
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGUnclampedDelayTime: 1.0 / 60]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
