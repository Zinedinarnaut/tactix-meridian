import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Atlas

@MainActor @Suite("Dot appearance")
struct DotAvatarTests {
    @Test func builtInsAreDistinctAndHaveSafeFallbacks() {
        let all = DotAvatarStyle.plush + DotAvatarStyle.pixel + [.custom]
        #expect(Set(all).count == all.count)
        #expect(Set(all) == Set(DotAvatarStyle.allCases))
        #expect(DotAvatarStyle.resolve("custom", hasImage: false) == .clare)
        #expect(DotAvatarStyle.resolve("future", hasImage: true) == .clare)
        for item in all {
            #expect(DotAvatarStyle.resolve(item.rawValue, hasImage: true) == item)
        }
    }

    @Test func animationHasNeutralPoseBlinkAndBusyState() {
        let rest = DotPose(time: 0, working: false)
        #expect(rest.eyes == 1 && rest.tilt == 0 && rest.lift == 0 && rest.yaw == 0 && rest.bounce == 0)
        #expect(DotPose(time: 3.1, working: false).eyes < 0.1)
        #expect(DotPose(time: 3.3, working: false).eyes == 1)
        #expect(DotPose(time: 0.4, working: true).bounce > 0)
    }

    @Test func encryptedImportRetainsAnimationAndPreservesSelectionAfterBadFiles() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop() }
        #expect(!dot.selectAvatar("custom"))
        #expect(dot.selectAvatar("owl"))
        let url = f.temp.appendingPathComponent("dot.gif")
        let gif = try animatedImage()
        try gif.write(to: url)
        let imageData = try DotAvatarImport.read(url)
        let decoded = try ProfileAvatarDecoder.decode(imageData)
        #expect(decoded.isAnimated)
        #expect(dot.setAvatarImage(imageData))
        #expect(dot.selectAvatar("custom"))
        let saved = try Data(contentsOf: f.vault.recordURL(for: "dot-appearance"))
        #expect(saved.range(of: imageData) == nil)
        #expect(saved.range(of: imageData.base64EncodedData()) == nil)
        dot.stop()
        #expect(dot.avatarImage == nil)
        dot.start(assistant: f.store)
        #expect(dot.avatarImage == gif && dot.avatarID == "custom")
        try Data("invalid".utf8).write(to: url)
        #expect(throws: (any Error).self) { try DotAvatarImport.read(url) }
        let oversized = Data(repeating: 0, count: DotAvatarStyle.imageLimit + 1)
        try oversized.write(to: url)
        #expect(throws: (any Error).self) { try DotAvatarImport.read(url) }
        #expect(!dot.setAvatarImage(oversized))
        #expect(dot.avatarImage == gif && dot.avatarID == "custom")
        #expect(dot.setAvatarImage(nil))
        #expect(dot.avatarID == "clare" && dot.avatarImage == nil)
    }

    private func animatedImage() throws -> Data {
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for color in [CGColor.black, CGColor.white] {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        }
        try #require(CGImageDestinationFinalize(writer))
        return data as Data
    }
}
