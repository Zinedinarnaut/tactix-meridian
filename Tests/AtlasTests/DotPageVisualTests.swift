import Foundation
import ImageIO
import Testing
@testable import Atlas

@MainActor @Suite("Dot page snapshots")
struct DotPageVisualTests {
    @Test func boundsAndPreservesAspectRatio() throws {
        for width in [1024, 2048] {
            let jpeg = try #require(DotPageVisual.jpeg(DotPiFixture.jpeg(width: width)))
            #expect(jpeg.count <= 2_000_000)
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == min(width, 1440))
            #expect(image.height == image.width * 768 / width)
        }
    }

    @Test func rejectsBrokenAndOversizePayloads() throws {
        let jpeg = try DotPiFixture.jpeg()
        #expect(DotPageVisual.jpeg(Data()) == nil)
        #expect(DotPageVisual.jpeg(jpeg.dropLast()) == nil)
        #expect(DotPageVisual.jpeg(Data([0xff, 0xd8, 0xff, 0xd9])) == nil)
        #expect(DotPageVisual.jpeg(jpeg + Data(count: 5_242_880) + jpeg) == nil)
    }
}
