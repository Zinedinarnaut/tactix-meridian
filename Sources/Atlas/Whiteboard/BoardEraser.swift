import Foundation

enum BoardEraser {
    /// Clip ink against the entire sweep between two pointer events. Both the
    /// eraser and the remaining round stroke caps have a physical radius.
    static func erase(_ items: [BoardItem], from a: CGPoint, to b: CGPoint, radius: CGFloat) -> [BoardItem] {
        guard radius.isFinite, radius > 0, a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else {
            return items
        }
        let sweep = Sweep(a, b)
        var result: [BoardItem]?
        for (index, item) in items.enumerated() {
            let r = radius + item.width / 2
            guard !item.locked, item.kind == .pen || item.kind == .marker,
                  let start = item.points.first,
                  sweep.overlaps(item.rect.minX, item.rect.minY, item.rect.maxX, item.rect.maxY, radius: r)
            else { result?.append(item); continue }

            if item.points.count == 1 {
                if sweep.contains(start, radius: r) {
                    if result == nil { result = Array(items[..<index]) }
                } else { result?.append(item) }
                continue
            }

            // Keep an index into the original samples. Even a stroke with
            // thousands of points needs no new buffers until a cut is found.
            var first = 0
            var leading: CGPoint?
            var keepID = true
            func emit(until end: Int, trailing: CGPoint? = nil) {
                guard end - first + (leading == nil ? 0 : 1) + (trailing == nil ? 0 : 1) >= 2 else { return }
                var points: [CGPoint] = []
                points.reserveCapacity(end - first + 2)
                if let leading { points.append(leading) }
                points.append(contentsOf: item.points[first..<end])
                if let trailing { points.append(trailing) }
                var part = item
                if !keepID { part.id = UUID() }
                keepID = false
                part.points = points
                part.rect = BoardItem.bounds(points)
                result?.append(part)
            }

            for i in 1..<item.points.count {
                let p = item.points[i - 1], q = item.points[i]
                guard let cut = sweep.intersection(p, q, radius: r) else { continue }
                if result == nil { result = Array(items[..<index]) }
                func point(_ t: CGFloat) -> CGPoint {
                    .init(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
                }
                emit(until: i, trailing: cut.lowerBound > 0 ? point(cut.lowerBound) : nil)
                first = i
                leading = cut.upperBound < 1 ? point(cut.upperBound) : nil
            }
            if first == 0 { result?.append(item) }
            else { emit(until: item.points.count) }
        }
        return result ?? items
    }

    private struct Sweep {
        let a: CGPoint, b: CGPoint
        let ux: CGFloat, uy: CGFloat, length: CGFloat

        init(_ a: CGPoint, _ b: CGPoint) {
            self.a = a
            self.b = b
            length = hypot(b.x - a.x, b.y - a.y)
            ux = length == 0 ? 1 : (b.x - a.x) / length
            uy = length == 0 ? 0 : (b.y - a.y) / length
        }

        func overlaps(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat,
                      radius: CGFloat) -> Bool {
            left < max(a.x, b.x) + radius && right > min(a.x, b.x) - radius &&
            top < max(a.y, b.y) + radius && bottom > min(a.y, b.y) - radius
        }

        func contains(_ p: CGPoint, radius: CGFloat) -> Bool {
            let x = p.x - a.x, y = p.y - a.y
            let t = min(length, max(0, x * ux + y * uy))
            return hypot(x - t * ux, y - t * uy) < radius
        }

        /// The capsule is convex, so a line can only enter and leave once.
        /// Intersect the two disks and the oriented strip, then take the span
        /// of their clipped intervals in segment parameter space [0, 1].
        func intersection(_ p: CGPoint, _ q: CGPoint, radius r: CGFloat) -> ClosedRange<CGFloat>? {
            guard overlaps(min(p.x, q.x), min(p.y, q.y), max(p.x, q.x), max(p.y, q.y), radius: r) else {
                return nil
            }
            let dx = q.x - p.x, dy = q.y - p.y
            let squared = dx * dx + dy * dy
            guard squared > 0 else { return contains(p, radius: r) ? 0...1 : nil }

            var lower: CGFloat = 1, upper: CGFloat = 0
            func include(_ lo: CGFloat, _ hi: CGFloat) {
                let left = max(0, lo), right = min(1, hi)
                guard right - left > 1e-10 else { return }
                lower = min(lower, left)
                upper = max(upper, right)
            }
            func disk(_ center: CGPoint) {
                let x = center.x - p.x, y = center.y - p.y
                let cross = x * dy - y * dx
                let remaining = r * r - cross * cross / squared
                guard remaining > 0 else { return }
                let t = (x * dx + y * dy) / squared
                let half = sqrt(remaining / squared)
                include(t - half, t + half)
            }
            disk(a)
            if length > 0 {
                disk(b)
                var lo: CGFloat = 0, hi: CGFloat = 1
                func clip(_ origin: CGFloat, _ direction: CGFloat, _ minValue: CGFloat, _ maxValue: CGFloat) {
                    if direction == 0 {
                        if origin <= minValue || origin >= maxValue { hi = -1 }
                        return
                    }
                    let t0 = (minValue - origin) / direction, t1 = (maxValue - origin) / direction
                    lo = max(lo, min(t0, t1))
                    hi = min(hi, max(t0, t1))
                }
                let x = p.x - a.x, y = p.y - a.y
                clip(x * ux + y * uy, dx * ux + dy * uy, 0, length)
                clip(y * ux - x * uy, dy * ux - dx * uy, -r, r)
                include(lo, hi)
            }
            guard upper > lower else { return nil }
            return (lower < 1e-10 ? 0 : lower)...(upper > 1 - 1e-10 ? 1 : upper)
        }
    }
}
