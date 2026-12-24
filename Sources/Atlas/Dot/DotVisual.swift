import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Only a visual reference to the current page should trigger a capture.
enum DotVisualIntent {
    static func matches(_ prompt: String) -> Bool {
        let text = String(prompt.prefix(1500)).lowercased().replacingOccurrences(of: "’", with: "'")
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\b(?:don't|do not|never|without|no)\b.{0,36}\b(?:capture|screen|screenshots?|share|images?|photos?|pictures?|look(?:ing)?|see|visuals?|view|watch)\b"#) { return false }
        if has(#"\b(?:what (?:can |do )?you see(?! as)|what(?:'s| is) (?:visible|on (?:my |the |this )?screen)|what does (?:this|it|this page) look like|look at (?:this|my screen)|read (?:my |the )?screen)\b"#) { return true }
        let object = #"(?:screenshots?|photos?|images?|pictures?|graphs?|charts?|diagrams?|figures?|illustrations?|visuals?|maps?|slides?|layouts?|colou?rs?|designs?|logos?|drawings?|video frames?|frames?|ui|interface|icons?|paintings?|dashboards?|infographics?)"#
        return has(#"\b(?:this|that|these|those|the|visible|current|attached|here|on screen|on this page|above)\b.{0,42}\b"# + object + #"\b"#) ||
            has(#"\b"# + object + #"\b.{0,40}\b(?:on (?:this|the) page|here|on screen|above)\b"#)
    }
}

/// Single-use images are kept outside the Codable chat and browser archives.
enum DotVisual {
    static let maxSourceBytes = 32 * 1_024 * 1_024
    static let maxJPEGBytes = 2 * 1_024 * 1_024

    enum Source: @unchecked Sendable {
        case file(URL), paste(Data), browser(CGImage)
        var title: String {
            switch self {
            case .file: "Image"
            case .paste: "Pasted image"
            case .browser: "Browser snapshot"
            }
        }
    }
    struct Picture: @unchecked Sendable {
        let jpeg: Data
        let preview: CGImage
        let title: String
    }

    nonisolated static func prepare(_ source: Source) throws -> Picture {
        let badImage = AssistantError.api("Choose a readable image up to 32 MB.")
        let data: Data
        switch source {
        case .file(let url):
            guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize, size > 0, size <= maxSourceBytes,
                  let handle = try? FileHandle(forReadingFrom: url) else { throw badImage }
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: maxSourceBytes + 1) else { throw badImage }
            data = bytes
        case .paste(let bytes): data = bytes
        case .browser(let image): return try encode(image, title: source.title)
        }
        guard !data.isEmpty, data.count <= maxSourceBytes,
              let decoded = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(decoded), let uti = UTType(type as String),
              uti.conforms(to: .image), !uti.conforms(to: .svg),
              let fields = CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil) as? [CFString: Any],
              let w = fields[kCGImagePropertyPixelWidth] as? Int, let h = fields[kCGImagePropertyPixelHeight] as? Int,
              (1...32_768).contains(w), (1...32_768).contains(h), w * h <= 100_000_000 else { throw badImage }
        try Task.checkCancellation()
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(1440, max(w, h))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(decoded, 0, options as CFDictionary) else { throw badImage }
        return try encode(image, title: source.title)
    }

    private static func encode(_ image: CGImage, title: String) throws -> Picture {
        let scale = min(1, 1440 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        let failed = AssistantError.api("Couldn’t prepare the image. Try a smaller picture.")
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failed }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        guard let flat = context.makeImage() else { throw failed }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { throw failed }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination), jpeg.length <= maxJPEGBytes else { throw failed }
        return .init(jpeg: jpeg as Data, preview: flat, title: title)
    }
}

@MainActor @Observable final class DotVisualDraft {
    private(set) var picture: DotVisual.Picture?
    private(set) var loading = false
    private(set) var error: String?
    private var credential: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?
    var active: Bool { loading || picture != nil || error != nil }

    func clear() {
        task?.cancel()
        task = nil
        loading = false
        picture = nil
        credential = nil
        error = nil
    }

    func choose(using assistant: AssistantStore) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Attach"
        if panel.runModal() == .OK, let url = panel.url { attach(.file(url), using: assistant) }
    }

    func attach(_ source: DotVisual.Source, using assistant: AssistantStore) {
        clear()
        guard assistant.usesGroq, assistant.groqConfigured else {
            error = "Images need Cloud. Choose it in Dot settings to continue."
            return
        }
        credential = assistant.groqCredentialID
        loading = true
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { try DotVisual.prepare(source) }
            let result = await withTaskCancellationHandler(operation: { await work.result }, onCancel: { work.cancel() })
            guard !Task.isCancelled, let self else { return }
            loading = false
            task = nil
            switch result {
            case .success(let image): picture = image
            case .failure(let problem): error = problem.localizedDescription
            }
        }
    }

    func payload(for assistant: AssistantStore) -> Data? {
        guard assistant.usesGroq, credential == assistant.groqCredentialID, let picture else { return nil }
        return picture.jpeg
    }
}

struct DotVisualChip: View {
    let visual: DotVisualDraft
    var body: some View {
        HStack(spacing: 10) {
            if let picture = visual.picture {
                Image(decorative: picture.preview, scale: 1).resizable().scaledToFit()
                    .frame(width: 54, height: 46).clipShape(RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(picture.title).font(.system(size: 12, weight: .medium))
                    Text("Cloud · this message only").font(.caption).foregroundStyle(.secondary)
                }
            } else if let error = visual.error {
                Text(error).font(.callout)
            } else {
                ProgressView().controlSize(.small)
                Text("Preparing image…").font(.callout)
            }
            Spacer(minLength: 0)
            ChromeButton(icon: "xmark", label: "Remove image") { visual.clear() }
        }.padding(8).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }
}
