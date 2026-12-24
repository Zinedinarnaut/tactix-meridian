import AppKit

@MainActor extension BoardRenderer {
    static func drawBranches(_ items: [BoardItem], mode: BoardMode, in ctx: CGContext) {
        guard mode == .mindMap else { return }
        let lookup = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        for node in items {
            guard let id = node.parentID, let parent = lookup[id] else { continue }
            let a = parent.center, b = node.center
            let vertical = abs(a.x - b.x) < max(70, (parent.rect.width + node.rect.width)/2)
            let midX = (a.x+b.x)/2, midY = (a.y+b.y)/2
            let start = vertical ? CGPoint(x: a.x, y: midY) : CGPoint(x: midX, y: a.y)
            let end = vertical ? CGPoint(x: b.x, y: midY) : CGPoint(x: midX, y: b.y)
            ctx.setLineWidth(parent.parentID == nil ? 3.8 : 2.6)
            ctx.setStrokeColor(node.color.inkColor.withAlphaComponent(0.76).cgColor)
            ctx.move(to: a)
            ctx.addCurve(to: b, control1: start, control2: end)
            ctx.strokePath()
        }
    }

    static func drawTopic(_ item: BoardItem, in ctx: CGContext) {
        let root = item.parentID == nil
        let r = item.rect
        let radius = min(17, min(r.width, r.height) * 0.38)
        let shape = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let hue = item.color.inkColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let base = root ? (hue.blended(withFraction: 0.38, of: .black) ?? hue) : NSColor.controlBackgroundColor
        ctx.setFillColor(base.cgColor)
        ctx.setShadow(offset: .init(width: 0, height: -3), blur: 8, color: NSColor.black.withAlphaComponent(0.15).cgColor)
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        if !root {
            ctx.setFillColor(hue.withAlphaComponent(0.09).cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
        }
        ctx.setStrokeColor(hue.withAlphaComponent(root ? 0.36 : 0.80).cgColor)
        ctx.setLineWidth(min(5, item.width))
        ctx.addPath(shape)
        ctx.strokePath()
    }

    static func photoMount(_ item: BoardItem, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setShadow(offset: CGSize(width: 1.5, height: -4), blur: 7, color: NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setFillColor(NSColor(white: 0.985, alpha: 1).cgColor)
        ctx.fill(item.rect.insetBy(dx: -8, dy: -8))
    }

    static func drawWebCard(_ item: BoardItem, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let r = item.rect
        let shape = CGPath(roundedRect: r, cornerWidth: 13, cornerHeight: 13, transform: nil)
        ctx.setShadow(offset: .init(width: 1, height: -3), blur: 9, color: NSColor.black.withAlphaComponent(0.20).cgColor)
        ctx.addPath(shape)
        ctx.setFillColor(NSColor(white: 0.995, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(shape)
        ctx.clip()
        guard r.width > 48 && r.height > 36 else { return }
        var y = r.minY
        if let thumbnail = decodedImage(item.image) {
            let thumb = CGRect(x: r.minX, y: y, width: r.width, height: min(128, r.height * 0.54))
            ctx.saveGState()
            ctx.clip(to: thumb)
            ctx.setFillColor(NSColor(white: 0.96, alpha: 1).cgColor)
            ctx.fill(thumb)
            let original = thumbnail.size
            let scale = min(thumb.width / original.width, thumb.height / original.height)
            let size = CGSize(width: scale * original.width, height: scale * original.height)
            let fitted = CGRect(x: thumb.midX - size.width/2, y: thumb.midY - size.height/2, width: size.width, height: size.height)
            thumbnail.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            ctx.restoreGState()
            y = thumb.maxY
        }
        y += 16
        let x = r.minX + 15
        let w = r.width-30
        func paragraph(_ text: String, font: NSFont, color: NSColor, height: CGFloat) -> CGFloat {
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byWordWrapping
            let value = NSAttributedString(string: String(text.prefix(1600)), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
            let area = CGRect(x: x, y: y, width: w, height: max(1, min(r.maxY-y-10, height)))
            value.draw(with: area, options: options)
            return ceil(value.boundingRect(with: area.size, options: options).height)
        }
        let host = item.source?.host() ?? "Web clip"
        let link = NSColor(srgbRed: 0.16, green: 0.37, blue: 0.69, alpha: 1)
        let domainHeight = paragraph(host, font: .systemFont(ofSize: 11, weight: .semibold), color: link, height: 15)
        y += domainHeight + 7
        let heading = item.sourceTitle?.isEmpty == false ? (item.sourceTitle ?? host) : host
        let labelHeight = paragraph(heading, font: .systemFont(ofSize: 16.5, weight: .semibold), color: .init(white: 0.12, alpha: 1), height: 43)
        y += labelHeight + 6
        if !item.text.isEmpty && y < r.maxY-24 {
            _ = paragraph(item.text, font: .systemFont(ofSize: 13.5), color: .init(white: 0.31, alpha: 1), height: r.height)
        }
    }

    static func drawThreads(_ items: [BoardItem], mode: BoardMode, in ctx: CGContext) {
        guard mode == .corkboard else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let lookup = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in items {
            guard let threads = item.threads else { continue }
            for target in threads {
                guard let other = lookup[target] else { continue }
                let a = item.pinPoint, b = other.pinPoint
                let path = CGMutablePath()
                path.move(to: a)
                let sag = min(32, hypot(a.x-b.x, a.y-b.y) * 0.07)
                path.addQuadCurve(to: b, control: CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2 + sag))
                ctx.setShadow(offset: .init(width: 1, height: -2), blur: 2, color: NSColor.black.withAlphaComponent(0.35).cgColor)
                ctx.setStrokeColor(NSColor(srgbRed: 0.62, green: 0.06, blue: 0.08, alpha: 1).cgColor)
                ctx.setLineWidth(2.7)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setLineWidth(0.85)
                ctx.setStrokeColor(NSColor(srgbRed: 1, green: 0.37, blue: 0.32, alpha: 0.85).cgColor)
                ctx.addPath(path)
                ctx.strokePath()
            }
        }
    }

    static func drawPins(_ items: [BoardItem], mode: BoardMode, in ctx: CGContext) {
        guard mode == .corkboard else { return }
        let visible = ctx.boundingBoxOfClipPath.insetBy(dx: -22, dy: -22)
        for pin in items where pin.isNode && visible.contains(pin.pinPoint) {
            pushpin(at: pin.pinPoint, context: ctx)
        }
    }

    private static func pushpin(at p: CGPoint, context ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: p.x, y: p.y)
        ctx.setFillColor(NSColor(white: 0.1, alpha: 0.4).cgColor)
        ctx.fillEllipse(in: .init(x: -2, y: -2, width: 4, height: 4))
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(NSColor(white: 0.42, alpha: 1).cgColor)
        ctx.move(to: .zero)
        ctx.addLine(to: CGPoint(x: 0, y: -8))
        ctx.strokePath()
        ctx.setShadow(offset: .init(width: 2.5, height: -4), blur: 3, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        let bulb = CGRect(x: -7.4, y: -16, width: 14.8, height: 14.8)
        ctx.setFillColor(NSColor(srgbRed: 0.58, green: 0.09, blue: 0.04, alpha: 1).cgColor)
        ctx.fillEllipse(in: bulb)
        ctx.addEllipse(in: bulb)
        ctx.clip()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        if let specular {
            ctx.drawRadialGradient(specular, startCenter: .init(x: -2.8, y: -12), startRadius: 0,
                endCenter: .init(x: -2, y: -10), endRadius: 10, options: .drawsAfterEndLocation)
        }
    }

    private static let specular = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [NSColor(white: 0.98, alpha: 1).cgColor, NSColor(srgbRed: 1, green: 0.38, blue: 0.32, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.8, green: 0.07, blue: 0.07, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.45, green: 0.02, blue: 0.025, alpha: 1).cgColor] as CFArray, locations: [0, 0.25, 0.65, 1])
}
