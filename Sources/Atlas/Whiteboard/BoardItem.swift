import AppKit

struct BoardDocument: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var items: [BoardItem]
    var updated = Date()
}

enum BoardKind: String, Codable, CaseIterable {
    case pen, marker, line, arrow, rectangle, ellipse, diamond, text, note, image, frame, topic, clip

    var usesPoints: Bool { [.pen, .marker, .line, .arrow].contains(self) }
    var canLabel: Bool { !usesPoints && self != .image && self != .clip }
    var hasFill: Bool { [.rectangle, .ellipse, .diamond].contains(self) }
}

enum BoardColor: String, Codable, CaseIterable {
    case ink, gray, red, orange, yellow, green, teal, blue, violet, pink
    var name: String { self == .ink ? "Ink" : rawValue.capitalized }
    var swatch: NSColor {
        switch self {
        case .ink: return .labelColor
        case .gray: return .systemGray
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .teal: return .systemTeal
        case .blue: return .systemBlue
        case .violet: return .systemPurple
        case .pink: return .systemPink
        }
    }

    var inkColor: NSColor {
        if self == .ink { return .labelColor }
        let raw = swatch
        let shade: CGFloat = self == .yellow ? 0.16 : 0.06
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return raw.blended(withFraction: dark ? 0.14 : shade, of: dark ? .white : .black) ?? raw
        }
    }

    var paperColor: NSColor {
        let rgb: UInt32
        switch self {
        case .ink: rgb = 0xF0F0EC
        case .gray: rgb = 0xD5D9E0
        case .red: rgb = 0xFFB9AE
        case .orange: rgb = 0xFFD09C
        case .yellow: rgb = 0xFFE68D
        case .green: rgb = 0xCBEEA6
        case .teal: rgb = 0xA3EFDF
        case .blue: rgb = 0xB8DAFF
        case .violet: rgb = 0xD9C6FF
        case .pink: rgb = 0xFFC1DD
        }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

struct BoardItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: BoardKind
    var rect: CGRect
    var points: [CGPoint] = []
    var color: BoardColor = .ink
    var width: CGFloat = 3
    var filled = false
    var text = ""
    var fontSize: CGFloat = 22
    var image: Data?
    var locked = false
    var group: UUID?
    // Optional fields keep board files and selections from 0.23 readable.
    var parentID: UUID?
    var threads: [UUID]?
    var sourceURL: String?
    var sourceTitle: String?
}

extension BoardItem {
    static func bounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var a = first, b = first
        for p in points {
            a.x = min(a.x, p.x); a.y = min(a.y, p.y)
            b.x = max(b.x, p.x); b.y = max(b.y, p.y)
        }
        return CGRect(x: a.x, y: a.y, width: max(b.x - a.x, 1), height: max(b.y - a.y, 1))
    }

    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let r = tolerance + width * 0.5
        guard rect.insetBy(dx: -r, dy: -r).contains(point) else { return false }
        if kind.usesPoints {
            guard var a = points.first else { return false }
            if hypot(a.x - point.x, a.y - point.y) <= r { return true }
            for b in points.dropFirst() {
                let dx = b.x - a.x, dy = b.y - a.y
                let t = min(1, max(0, ((point.x-a.x)*dx + (point.y-a.y)*dy) / max(0.00001, dx*dx+dy*dy)))
                if hypot(a.x + t*dx - point.x, a.y + t*dy - point.y) <= r { return true }
                a = b
            }
            return false
        }
        let x = abs(point.x - rect.midX) / (rect.width / 2 + r)
        let y = abs(point.y - rect.midY) / (rect.height / 2 + r)
        switch kind {
        case .ellipse: return x*x + y*y <= 1
        case .diamond: return x+y <= 1
        case .frame: return point.y < rect.minY + 38 || !rect.insetBy(dx: r, dy: r).contains(point)
        default: return true
        }
    }

    func transformed(from source: CGRect, to destination: CGRect) -> Self {
        var result = self
        let sx = destination.width / max(1, source.width), sy = destination.height / max(1, source.height)
        func map(_ p: CGPoint) -> CGPoint {
            .init(x: destination.minX + (p.x - source.minX) * sx, y: destination.minY + (p.y - source.minY) * sy)
        }
        result.rect = CGRect(origin: map(rect.origin), size: CGSize(width: rect.width * sx, height: rect.height * sy))
        result.points = points.map(map)
        return result
    }
}

extension Array where Element == BoardItem {
    var boardBounds: CGRect {
        reduce(CGRect.null) { $0.union($1.rect) }
    }
}
