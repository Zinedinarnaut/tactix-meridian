import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// Only a decoded and resized still image enters a board. Embedded metadata,
/// extra frames and references to the source file stay out of the vault.
struct BoardImage: Sendable {
    static let types: [UTType] = [.png, .jpeg, .heic, .heif, .gif, .webP, .tiff, .bmp]
    static let maximumInput = 32 * 1024 * 1024
    static let maximumStored = 3 * 1024 * 1024
    let data: Data
    let size: CGSize

    static func read(_ url: URL) -> BoardImage? {
        guard url.isFileURL, url.host?.isEmpty != false || url.host?.lowercased() == "localhost" else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fd = url.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { return -1 }
            return Darwin.open(name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= maximumInput,
              let bytes = try? file.read(upToCount: maximumInput + 1),
              bytes.count == info.st_size else { return nil }
        return decode(bytes)
    }

    static func decode(_ bytes: Data, fromSelection: Bool = false) -> BoardImage? {
        guard !bytes.isEmpty, bytes.count <= maximumInput,
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let name = CGImageSourceGetType(source) as String?, types.contains(where: { $0.identifier == name }),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...32768).contains(w), (1...32768).contains(h), w * h <= 64_000_000 else { return nil }
        // A board selection only contains the previously normalized format.
        if fromSelection && (name != UTType.png.identifier || max(w, h) > 2048) { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        for limit in [2048, 1400, 1024, 800] {
            let scale = min(1, CGFloat(limit) / CGFloat(max(image.width, image.height)))
            let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
            let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
            let bytes = NSMutableData()
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            context.interpolationQuality = .high
            let size = CGSize(width: width, height: height)
            context.draw(image, in: CGRect(origin: .zero, size: size))
            guard let still = context.makeImage() else { return nil }
            CGImageDestinationAddImage(output, still, nil)
            guard CGImageDestinationFinalize(output) else { return nil }
            if bytes.length <= maximumStored { return BoardImage(data: bytes as Data, size: size) }
        }
        return nil
    }
}

private enum BoardClipboard {
    static let type = NSPasteboard.PasteboardType("com.ziz.native-atlas.whiteboard.items.v1")
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumText = 64 * 1024

    static func valid(_ items: [BoardItem]) -> Bool {
        guard (1...3000).contains(items.count) else { return false }
        var points = 0, text = 0, images = 0, imageBytes = 0
        func inRange(_ point: CGPoint) -> Bool {
            abs(point.x) <= 10_000_000 && abs(point.y) <= 10_000_000
        }
        for item in items {
            points += item.points.count
            text += item.text.utf8.count
            guard points <= 200_000, text <= 512 * 1024, item.text.utf8.count <= maximumText,
                  item.kind.usesPoints == !item.points.isEmpty,
                  item.points.allSatisfy(inRange), inRange(item.rect.origin),
                  item.rect.size.width > 0, item.rect.size.width <= 2_000_000,
                  item.rect.size.height > 0, item.rect.size.height <= 2_000_000,
                  item.width > 0, item.width <= 256, (1...512).contains(item.fontSize),
                  (item.kind == .clip || ((item.kind == .image) == (item.image != nil))),
                  item.kind != .clip || item.source != nil, (item.sourceTitle?.utf8.count ?? 0) <= maximumText,
                  (item.threads?.count ?? 0) <= 3000 else { return false }
            if let data = item.image {
                images += 1
                imageBytes += data.count
                guard images <= 24, data.count <= BoardImage.maximumStored, imageBytes <= 11 * 1024 * 1024 else { return false }
            }
        }
        return true
    }

    static func decode(_ data: Data) -> [BoardItem]? {
        guard data.count <= maximumBytes,
              var items = try? JSONDecoder().decode([BoardItem].self, from: data),
              Set(items.map(\.id)).count == items.count, valid(items) else { return nil }
        // A custom pasteboard type is public input. Never trust an embedded
        // image just because the JSON looks like an Atlas selection.
        for i in items.indices where items[i].image != nil {
            guard let bytes = items[i].image, let image = BoardImage.decode(bytes, fromSelection: true) else { return nil }
            items[i].image = image.data
        }
        return valid(items) ? items : nil
    }
}

@MainActor extension BoardEditor {
    func chooseImage() {
        focus()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = BoardImage.types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Insert"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        insertImage(from: url, at: center)
    }

    func insertImage(from url: URL, at point: CGPoint) {
        importImage(at: point) { BoardImage.read(url) }
    }

    private func importImage(at point: CGPoint, decode: @escaping @Sendable () -> BoardImage?) {
        guard let id = library.current?.id else { return }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { decode() }.value
            guard let self, self.library.current?.id == id else { return }
            guard let image = result else {
                self.issue = "TACTIX Meridian couldn’t read this image. Choose a local image under 32 MB."
                return
            }
            let ratio = min(1, 520 / image.size.width, 380 / image.size.height,
                            self.viewport.width * 0.65 / self.scale / image.size.width,
                            self.viewport.height * 0.65 / self.scale / image.size.height)
            let rect = CGRect(x: 0, y: 0, width: max(1, image.size.width * ratio), height: max(1, image.size.height * ratio))
            self.place([BoardItem(kind: .image, rect: rect, image: image.data)], at: point)
        }
    }

    private func place(_ additions: [BoardItem], at point: CGPoint) {
        let bounds = additions.boardBounds
        guard !bounds.isNull, point.x.isFinite, point.y.isFinite else { return }
        focus()
        let anchor = snapped(point)
        insert(additions, offset: CGSize(width: anchor.x - bounds.midX, height: anchor.y - bounds.midY))
        canvas?.refreshCursor()
    }

    func paste(_ pasteboard: NSPasteboard = .general, at point: CGPoint? = nil) {
        guard library.current != nil else { return }
        let location = point ?? center
        if let data = pasteboard.data(forType: BoardClipboard.type) {
            guard let additions = BoardClipboard.decode(data) else {
                issue = "This selection is too large or damaged. Try copying fewer items."
                return
            }
            place(additions, at: location)
            return
        }
        if let rawURL = pasteboard.string(forType: .fileURL), let url = URL(string: rawURL), url.isFileURL {
            insertImage(from: url, at: location)
            return
        }
        let formats = BoardImage.types.map { NSPasteboard.PasteboardType($0.identifier) }
        if let type = pasteboard.availableType(from: formats), let data = pasteboard.data(forType: type) {
            importImage(at: location) { BoardImage.decode(data) }
            return
        }
        guard let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL),
              !text.isEmpty, text.utf8.count <= BoardClipboard.maximumText else {
            issue = "Copy a selection, image, link or up to 64 KB of text to paste here."
            return
        }
        if library.mode == .mindMap, text.count <= 500 {
            place([BoardGraph.topic(text, parent: nil, color: .blue)], at: location)
            return
        }
        let width = min(500, max(160, viewport.width * 0.55 / scale))
        let sticky = library.mode == .corkboard
        var item = BoardItem(kind: sticky ? .note : .text, rect: .zero, color: sticky ? noteColor : color,
                             text: text, fontSize: sticky ? 18 : fontSize)
        let measure = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: BoardRenderer.font(item)])
        item.rect = CGRect(x: 0, y: 0, width: min(width, max(96, ceil(measure.width))) + 8,
                           height: max(fontSize * 1.5, ceil(measure.height)) + 10)
        if sticky {
            item.rect.size.width = max(188, item.rect.width + 26)
            item.rect.size.height = max(165, item.rect.height + 32)
        }
        place([item], at: location)
    }

    @discardableResult func copySelection() -> Bool { copySelection(to: .general) }

    @discardableResult func copySelection(to pasteboard: NSPasteboard) -> Bool {
        let selection = selected
        guard !selection.isEmpty else { return false }
        guard BoardClipboard.valid(selection), let data = try? JSONEncoder().encode(selection),
              data.count <= BoardClipboard.maximumBytes else {
            issue = "This selection is too large to copy. Try fewer items or export the board."
            return false
        }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: BoardClipboard.type) else { return false }
        let text = selection.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty { item.setString(text, forType: .string) }
        if let png = try? render(selection, as: .png) { item.setData(png, forType: .png) }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            issue = "The clipboard is unavailable. Please try copying again."
            return false
        }
        return true
    }

    func exportPDF() { export(as: .pdf) }
    func exportPNG() { export(as: .png) }

    private func render(_ content: [BoardItem], as type: UTType) throws -> Data {
        let appearance = canvas?.effectiveAppearance ?? NSAppearance.currentDrawing()
        var result: Result<Data, Error>?
        appearance.performAsCurrentDrawingAppearance {
            result = Result {
                if type == .pdf { return try BoardRenderer.pdf(content, mode: library.mode) }
                return try BoardRenderer.png(content, mode: library.mode)
            }
        }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private func export(as type: UTType) {
        focus()
        guard let board = library.current, !board.items.isEmpty else {
            issue = "Add something to the board before exporting it."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let avoid = CharacterSet.controlCharacters.union(.init(charactersIn: "/:"))
        let title = board.title.components(separatedBy: avoid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = (title.isEmpty ? "Whiteboard" : String(title.prefix(64))) + (type == .pdf ? ".pdf" : ".png")
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try render(board.items, as: type)
            try data.write(to: url, options: .atomic)
        } catch {
            issue = error is CocoaError ? "TACTIX Meridian couldn’t save this file. Try another location." : error.localizedDescription
        }
    }
}
