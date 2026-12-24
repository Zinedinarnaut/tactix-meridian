import AppKit
import ImageIO
import Testing
@testable import Atlas

@MainActor @Suite("Whiteboard rendering and export", .serialized)
struct BoardRendererTests {
    private func image(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func renderPDF(_ data: Data) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: data as CFData))
        let document = try #require(CGPDFDocument(provider))
        #expect(document.numberOfPages == 1)
        let page = try #require(document.page(at: 1))
        let rect = page.getBoxRect(.mediaBox)
        let context = try bitmap(width: Int(rect.width), height: Int(rect.height))
        context.drawPDFPage(page)
        return try #require(context.makeImage())
    }

    private func sample(_ image: CGImage, row: CGFloat) throws -> [UInt8] {
        let region = CGRect(x: image.width / 2, y: Int(CGFloat(image.height) * row), width: 1, height: 1)
        let pixel = try #require(image.cropping(to: region))
        let context = try bitmap(width: 1, height: 1)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let address = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: address, count: 4))
    }

    @Test func preservesWorldOrientationOrderAndPastedImages() throws {
        let upper = CGRect(x: -120, y: -120, width: 240, height: 100)
        let lower = upper.offsetBy(dx: 0, dy: 140)
        let items = [
            BoardItem(kind: .note, rect: upper, color: .green),
            BoardItem(kind: .rectangle, rect: upper, color: .red, filled: true),
            BoardItem(kind: .note, rect: lower, color: .green)
        ]
        let png = try BoardRenderer.png(items)
        let raster = try image(png)
        let vector = try renderPDF(BoardRenderer.pdf(items))
        #expect(raster.width == 2 * vector.width && raster.height == 2 * vector.height)
        let pasted = [BoardItem(kind: .image, rect: upper.union(lower), image: png)]
        for page in [raster, vector, try image(BoardRenderer.png(pasted)), try renderPDF(BoardRenderer.pdf(pasted))] {
            let first = try sample(page, row: 0.30)
            let last = try sample(page, row: 0.70)
            #expect(first[0] > first[1])
            #expect(last[1] > last[0])
            #expect(first[3] == 255 && last[3] == 255)
        }
    }

    @Test func emptyBrokenAndNonfiniteExportsFailCleanly() throws {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 60)
        let invalid = BoardItem(kind: .pen, rect: rect, points: [.init(x: CGFloat.infinity, y: 0)])
        let unreadable = BoardItem(kind: .image, rect: rect, image: Data([1, 2, 3]))
        for items in [[], [invalid], [unreadable]] {
            #expect(throws: (any Error).self) { try BoardRenderer.png(items) }
            #expect(throws: (any Error).self) { try BoardRenderer.pdf(items) }
        }
    }

    @Test func distantStrokesBoundRasterAllocation() throws {
        let p = CGPoint(x: -500_000, y: 120), q = CGPoint(x: 500_000, y: 125)
        let stroke = BoardItem(kind: .arrow, rect: BoardItem.bounds([p, q]), points: [p, q], width: 20)
        let raster = try image(BoardRenderer.png([stroke]))
        #expect(raster.width <= 8192)
        #expect(raster.height >= 1)
        #expect(raster.width * raster.height <= 16_777_216)
    }

    @Test func dryEraseTapAndHighlighterOpacity() throws {
        let light = try #require(NSAppearance(named: .aqua))
        light.performAsCurrentDrawingAppearance {
            do {
                let tap = CGPoint(x: 41, y: 57)
                for points in [[tap], [tap, tap]] {
                    let item = BoardItem(kind: .pen, rect: BoardItem.bounds(points), points: points, width: 5)
                    let dot = try sample(image(BoardRenderer.png([item])), row: 0.5)
                    #expect(dot[0] < 65)
                }
                let points = [CGPoint(x: -30, y: 7), CGPoint(x: 30, y: 7)]
                let item = BoardItem(kind: .marker, rect: BoardItem.bounds(points), points: points, width: 16)
                let highlight = try sample(image(BoardRenderer.png([item])), row: 0.5)
                #expect(highlight[0] > 100 && highlight[0] < 220)
            } catch { Issue.record(error) }
        }
    }

    @Test func inkAndMultilineLabelsInBothAppearances() throws {
        let items = BoardKind.allCases.filter { $0 != .image }.enumerated().map { index, kind in
            let rect = CGRect(x: index % 4 * 220, y: index / 4 * 175, width: 195, height: 146)
            let points = [rect.origin, CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.midY)]
            return BoardItem(kind: kind, rect: rect, points: kind.usesPoints ? points : [],
                             color: kind == .note ? .yellow : .blue, width: 4, filled: kind.hasFill,
                             text: kind.canLabel ? "First line\nSecond line" : "", fontSize: 14)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let a = try #require(NSAppearance(named: appearance))
            a.performAsCurrentDrawingAppearance {
                do {
                    let png = try BoardRenderer.png(items)
                    let pdf = try BoardRenderer.pdf(items)
                    #expect(try image(png).width > 800)
                    #expect(try renderPDF(pdf).height > 350)
                } catch { Issue.record(error) }
            }
        }
    }
}
