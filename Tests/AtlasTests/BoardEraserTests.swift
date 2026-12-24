import Foundation
import Testing
@testable import Atlas

@Suite("Whiteboard ink eraser")
struct BoardEraserTests {
    private func ink(_ points: [CGPoint], _ kind: BoardKind = .pen, width: CGFloat = 2) -> BoardItem {
        BoardItem(kind: kind, rect: BoardItem.bounds(points), points: points, color: .teal, width: width)
    }
    private func p(_ x: CGFloat, _ y: CGFloat = 0) -> CGPoint { .init(x: x, y: y) }

    @Test func oneFastSwipeSplitsSparseInkAndPreservesStacking() throws {
        let dots = ink([p(0, -40)])
        var stroke = ink([p(-100), p(100)], .marker, width: 10)
        stroke.group = UUID()
        let tail = ink([p(20, 20), p(30, 30)])
        let output = BoardEraser.erase([dots, stroke, tail], from: p(0, -100), to: p(0, 100), radius: 5)
        // The dot lies on the sweep. The cut leaves an extra half-width at
        // either end so the marker's round caps stay outside the erased area.
        try #require(output.count == 3)
        #expect(output[0].id == stroke.id)
        #expect(output[1].id != stroke.id)
        #expect(output[2] == tail)
        #expect(output[0].points == [p(-100), p(-10)])
        let start = try #require(output[1].points.first)
        #expect(abs(start.x - 10) < 1e-8)
        for part in output.prefix(2) {
            #expect(part.color == .teal && part.kind == .marker && part.width == 10)
            #expect(part.group == stroke.group)
            #expect(part.rect == BoardItem.bounds(part.points))
        }
        let repeated = BoardEraser.erase(output, from: p(0, 100), to: p(0, -100), radius: 5)
        #expect(repeated == output)
    }

    @Test func clickAndEndpointCapsCutAtExactCrossings() throws {
        let line = ink([p(-30, 3), p(30, 3)])
        let clicked = BoardEraser.erase([line], from: .zero, to: .zero, radius: 4)
        try #require(clicked.count == 2)
        let left = try #require(clicked.first?.points.last)
        let right = try #require(clicked.last?.points.first)
        #expect(abs(left.x + 4) < 1e-9 && abs(right.x - 4) < 1e-9)
        let swept = BoardEraser.erase([line], from: p(-10), to: p(10), radius: 4)
        try #require(swept.count == 2)
        let lower = try #require(swept.first?.points.last)
        let upper = try #require(swept.last?.points.first)
        #expect(abs(lower.x + 14) < 1e-9 && abs(upper.x - 14) < 1e-9)
    }

    @Test func preservesLockedAndNonInkItemsAndMisses() {
        var protected = ink([p(-1), p(1)])
        protected.locked = true
        let others = BoardKind.allCases.filter { $0 != .pen && $0 != .marker }.map { ink([p(-4), p(4)], $0) }
        let tangent = ink([p(0, 6), p(10, 6)])
        let missed = ink([p(-40), p(-40, 40), p(40, 40), p(40)])
        let untouched = [protected, tangent, missed] + others
        #expect(BoardEraser.erase(untouched, from: .zero, to: p(10), radius: 5) == untouched)
        let empty = ink([])
        #expect(BoardEraser.erase([ink([.zero]), ink([.zero, .zero]), empty],
                                  from: .zero, to: .zero, radius: 5) == [empty])
    }

    @Test func oneStrokeCanLeaveSeveralSeparateFragments() throws {
        let line = ink([p(-20), p(0), p(0), p(20), p(20, 10), p(-20, 10), p(-20, 20), p(20, 20)])
        let pieces = BoardEraser.erase([line], from: p(0, -5), to: p(0, 25), radius: 4)
        try #require(pieces.count == 4)
        #expect(Set(pieces.map(\.id)).count == 4)
        #expect(pieces[0].points == [p(-20), p(-5)])
        #expect(pieces[1].points == [p(5), p(20), p(20, 10), p(5, 10)])
        #expect(pieces[2].points == [p(-5, 10), p(-20, 10), p(-20, 20), p(-5, 20)])
        #expect(pieces[3].points == [p(5, 20), p(20, 20)])
    }

    @Test func diagonalAndEndOnlyTrimmingKeepFirstSurvivingID() throws {
        let stroke = ink([.zero, p(80)])
        let result = BoardEraser.erase([stroke], from: p(-40, -40), to: p(40, 40), radius: 4)
        try #require(result.count == 1)
        let start = try #require(result.first?.points.first)
        #expect(abs(start.x - 5 * sqrt(2)) < 1e-8)
        #expect(result.first?.id == stroke.id)
        let trimmed = BoardEraser.erase(result, from: p(80), to: p(80), radius: 4)
        let end = try #require(trimmed.first?.points.last)
        #expect(abs(end.x - 75) < 1e-8)
        #expect(trimmed.first?.id == stroke.id)
    }
}
