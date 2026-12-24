import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The interactive view and both exporters draw in the same top-left world coordinates.
@MainActor enum BoardRenderer {
    private static let images: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    static func draw(_ item: BoardItem, mode: BoardMode = .whiteboard) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let ink = item.color.inkColor
        context.setLineWidth(item.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(ink.cgColor)

        switch item.kind {
        case .pen, .marker, .line, .arrow:
            stroke(item, in: context)
        case .note:
            note(item, in: context)
        case .topic:
            drawTopic(item, in: context)
        case .clip:
            drawWebCard(item, in: context)
        case .frame:
            let path = rounded(item.rect, radius: 13)
            context.setFillColor(ink.withAlphaComponent(0.045).cgColor)
            context.addPath(path)
            context.fillPath()
            context.setStrokeColor(ink.withAlphaComponent(0.65).cgColor)
            context.setLineDash(phase: 0, lengths: [8, 6])
            context.addPath(path)
            context.strokePath()
        case .rectangle, .ellipse, .diamond:
            let r = item.rect
            if item.kind == .rectangle {
                context.addPath(rounded(r, radius: 10))
            } else if item.kind == .ellipse {
                context.addEllipse(in: r)
            } else {
                context.move(to: CGPoint(x: r.midX, y: r.minY))
                context.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                context.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                context.addLine(to: CGPoint(x: r.minX, y: r.midY))
                context.closePath()
            }
            context.setFillColor(item.color.paperColor.cgColor)
            context.drawPath(using: item.filled ? .fillStroke : .stroke)
        case .text:
            break
        case .image:
            if mode == .corkboard { photoMount(item, in: context) }
            if let image = decodedImage(item.image) {
                image.draw(in: item.rect, from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            } else {
                context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
                context.stroke(item.rect, width: 1)
                NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
                    .draw(in: item.rect, from: .zero, operation: .sourceOver, fraction: 0.4, respectFlipped: true, hints: nil)
            }
        }
        guard item.kind.canLabel, !item.text.isEmpty else { return }
        let box = textRect(item)
        context.clip(to: box)
        let label = attributedText(item)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var origin = box
        if alignment(item) == .center {
            let size = label.boundingRect(with: box.size, options: options)
            origin.origin.y += max(0, floor((box.height - size.height) / 2))
        }
        label.draw(with: origin, options: options)
    }

    // The NSTextView overlay uses these metrics as well.
    static func textRect(_ item: BoardItem) -> CGRect {
        let r = item.rect
        let inset: CGFloat
        switch item.kind {
        case .note: inset = 14
        case .topic: inset = 13
        case .frame: inset = 12
        case .rectangle: inset = 8
        case .ellipse: return r.insetBy(dx: r.width * 0.15, dy: r.height * 0.15)
        case .diamond: return r.insetBy(dx: r.width * 0.25, dy: r.height * 0.25)
        default: inset = 2
        }
        return r.insetBy(dx: min(inset, r.width * 0.2), dy: min(inset, r.height * 0.2))
    }

    static func alignment(_ item: BoardItem) -> NSTextAlignment {
        item.kind.hasFill || item.kind == .topic ? .center : .left
    }

    static func textColor(_ item: BoardItem) -> NSColor {
        if item.kind == .topic { return item.parentID == nil ? .white : .labelColor }
        if item.kind == .note || (item.kind.hasFill && item.filled) {
            return NSColor(srgbRed: 0.13, green: 0.13, blue: 0.16, alpha: 1)
        }
        return item.kind.hasFill ? .labelColor : item.color.inkColor
    }

    static func font(_ item: BoardItem) -> NSFont {
        let weight: NSFont.Weight = item.kind == .frame || item.kind == .topic ? .semibold : item.kind == .text ? .regular : .medium
        return .systemFont(ofSize: item.fontSize, weight: weight)
    }

    private static func attributedText(_ item: BoardItem) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment(item)
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: item.text, attributes: [
            .font: font(item), .foregroundColor: textColor(item), .paragraphStyle: style
        ])
    }

    private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func stroke(_ item: BoardItem, in context: CGContext) {
        guard let start = item.points.first, let end = item.points.last else { return }
        let freehand = item.kind == .pen || item.kind == .marker
        if freehand {
            let color = item.kind == .marker ? item.color.swatch : item.color.inkColor
            context.setStrokeColor(color.withAlphaComponent(1).cgColor)
            context.setAlpha(item.kind == .marker ? 0.34 : 0.94)
        }
        if item.points.count == 1 || (start == end && item.points.allSatisfy({ $0 == start })) {
            let color = item.kind == .marker ? item.color.swatch : item.color.inkColor
            context.setFillColor(color.withAlphaComponent(1).cgColor)
            context.translateBy(x: start.x, y: start.y)
            if freehand {
                context.rotate(by: -0.55)
                context.scaleBy(x: 1, y: 0.76)
            }
            context.fillEllipse(in: CGRect(x: -item.width / 2, y: -item.width / 2, width: item.width, height: item.width))
            return
        }
        if freehand {
            let path = CGMutablePath()
            path.move(to: start)
            // Quadratic segments join at the midpoints of successive samples.
            for i in 1..<(item.points.count - 1) {
                let p = item.points[i], q = item.points[i + 1]
                path.addQuadCurve(to: CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2), control: p)
            }
            path.addLine(to: end)
            // Path coordinates are fixed when added. Rotate and flatten just the nib
            // at stroke time for a dry-erase tip with rounded ends and varying width.
            context.addPath(path)
            context.saveGState()
            context.rotate(by: -0.55)
            context.scaleBy(x: 1, y: 0.76)
            let broad = item.kind == .pen && item.width >= 5
            if broad { context.setAlpha(0.83) }
            context.strokePath()
            context.restoreGState()
            if broad {
                // One denser band leaves a faint, consistent streak at the nib edge.
                context.translateBy(x: item.width * 0.03, y: item.width * 0.05)
                context.addPath(path)
                context.rotate(by: -0.55)
                context.scaleBy(x: 1, y: 0.76)
                context.setAlpha(0.7)
                context.setLineWidth(item.width * 0.78)
                context.strokePath()
            }
            return
        }
        context.move(to: start)
        context.addLine(to: end)
        if item.kind == .arrow {
            let dx = end.x - start.x, dy = end.y - start.y
            let angle = atan2(dy, dx)
            let length = min(max(12, item.width * 3.6), hypot(dx, dy) * 0.48)
            for a in [angle - 0.48, angle + 0.48] {
                context.move(to: end)
                context.addLine(to: CGPoint(x: end.x - length * cos(a), y: end.y - length * sin(a)))
            }
        }
        context.strokePath()
    }

    private static func note(_ item: BoardItem, in context: CGContext) {
        let r = item.rect
        let fold = min(22, r.width * 0.15, r.height * 0.15)
        let a = CGPoint(x: r.maxX, y: r.maxY - fold)
        let b = CGPoint(x: r.maxX - fold, y: r.maxY)
        let radius = min(5, fold / 2)
        let path = CGMutablePath()
        path.move(to: a)
        path.addLine(to: b)
        let sw = CGPoint(x: r.minX, y: r.maxY)
        let nw = CGPoint(x: r.minX, y: r.minY)
        let ne = CGPoint(x: r.maxX, y: r.minY)
        path.addArc(tangent1End: sw, tangent2End: nw, radius: radius)
        path.addArc(tangent1End: nw, tangent2End: ne, radius: radius)
        path.addArc(tangent1End: ne, tangent2End: a, radius: radius)
        path.closeSubpath()
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: NSColor.black.withAlphaComponent(0.16).cgColor)
        context.setFillColor(item.color.paperColor.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.07).cgColor)
        context.setLineWidth(0.8)
        context.strokePath()

        let corner = CGPoint(x: b.x, y: a.y)
        context.move(to: b)
        context.addArc(tangent1End: corner, tangent2End: a, radius: radius)
        context.addLine(to: a)
        context.closePath()
        context.setFillColor(NSColor.black.withAlphaComponent(0.13).cgColor)
        context.fillPath()
    }

    static func decodedImage(_ data: Data?) -> NSImage? {
        guard let data, !data.isEmpty else { return nil }
        let key = data as NSData
        if let hit = images.object(forKey: key) { return hit }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        images.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height + data.count)
        return image
    }
}

extension BoardRenderer {
    private enum ExportError: LocalizedError {
        case empty, invalid, image, failed
        var errorDescription: String? {
            switch self {
            case .empty: "Add something to the board before exporting it."
            case .invalid: "The board contains invalid drawing coordinates."
            case .image: "An image on this board could not be decoded. Replace it and try again."
            case .failed: "TACTIX Meridian couldn’t create the export. Try a smaller selection."
            }
        }
    }

    private static func extent(_ items: [BoardItem]) throws -> CGRect {
        var result = CGRect.null
        for item in items {
            if item.kind == .image || (item.kind == .clip && item.image != nil), decodedImage(item.image) == nil { throw ExportError.image }
            guard item.width.isFinite, item.width > 0, item.fontSize.isFinite, item.fontSize > 0,
                  item.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw ExportError.invalid }
            let bounds = item.kind.usesPoints ? BoardItem.bounds(item.points) : item.rect
            guard [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy({ $0.isFinite }) else {
                throw ExportError.invalid
            }
            let outset = item.kind == .arrow ? max(12, item.width * 2.4) : item.width / 2
            result = result.union(bounds.insetBy(dx: -outset, dy: -outset))
        }
        guard !result.isNull else { throw ExportError.empty }
        let padded = result.insetBy(dx: -32, dy: -32).integral
        guard padded.width.isFinite, padded.height.isFinite, padded.width > 0, padded.height > 0 else {
            throw ExportError.invalid
        }
        return padded
    }

    private static func paint(_ items: [BoardItem], mode: BoardMode, bounds: CGRect, scale: CGFloat, size: CGSize, in context: CGContext) {
        let previous = NSGraphicsContext.current
        context.saveGState()
        defer {
            NSGraphicsContext.current = previous
            context.restoreGState()
        }
        context.setFillColor(NSColor.textBackgroundColor.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        if mode == .corkboard {
            // Keep exports legible on paper with a quiet warm background.
            context.setFillColor(NSColor(srgbRed: 0.93, green: 0.85, blue: 0.72, alpha: 1).cgColor)
            context.fill(bounds.insetBy(dx: -2, dy: -2))
        }
        drawBranches(items, mode: mode, in: context)
        drawThreads(items, mode: mode, in: context)
        for item in items { draw(item, mode: mode) }
        drawPins(items, mode: mode, in: context)
    }

    static func png(_ items: [BoardItem], mode: BoardMode = .whiteboard) throws -> Data {
        let bounds = try extent(items)
        // Prefer a 2× rendering. Bound both the longest side and the raw RGBA buffer (64 MiB).
        let scale = min(2, 8192 / max(bounds.width, bounds.height), sqrt(16_777_216 / bounds.width / bounds.height))
        guard scale.isFinite, scale > 0 else { throw ExportError.invalid }
        let w = max(1, Int(bounds.width * scale)), h = max(1, Int(bounds.height * scale))
        let bytes = NSMutableData()
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw ExportError.failed }
        paint(items, mode: mode, bounds: bounds, scale: scale, size: CGSize(width: w, height: h), in: context)
        guard let image = context.makeImage() else { throw ExportError.failed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.failed }
        return bytes as Data
    }

    static func pdf(_ items: [BoardItem], mode: BoardMode = .whiteboard) throws -> Data {
        let bounds = try extent(items)
        let scale = min(1, 14_400 / max(bounds.width, bounds.height))
        var page = CGRect(x: 0, y: 0, width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ExportError.failed }
        context.beginPDFPage(nil)
        paint(items, mode: mode, bounds: bounds, scale: scale, size: page.size, in: context)
        context.endPDFPage()
        context.closePDF()
        guard bytes.length > 0 else { throw ExportError.failed }
        return bytes as Data
    }
}
