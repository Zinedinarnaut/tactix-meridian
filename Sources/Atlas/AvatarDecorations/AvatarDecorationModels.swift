import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AvatarDecorationError: LocalizedError {
    case invalidSelection, invalidCatalog, invalidAsset, unavailable, superseded
    var errorDescription: String? {
        switch self {
        case .invalidSelection: "This decoration selection could not be verified. Your existing choice has been kept."
        case .invalidCatalog: "The decoration collection is unavailable. Your existing choice has been kept."
        case .invalidAsset: "This decoration could not be verified. Its still preview has been kept."
        case .unavailable: "Connect to your account to load the animated decoration. Its still preview is available offline."
        case .superseded: "A newer decoration choice has already been applied."
        }
    }
}

struct AvatarDecorationSelection: Codable, Equatable, Sendable {
    var version = 1
    let id: String
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 1_024, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["version", "id"], let selection = try? JSONDecoder().decode(Self.self, from: data),
              selection.version == 1, isValidID(selection.id) else { throw AvatarDecorationError.invalidSelection }
        return selection
    }
    func encoded() throws -> Data {
        guard version == 1, Self.isValidID(id) else { throw AvatarDecorationError.invalidSelection }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

struct AvatarDecorationEntry: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let byteCount: Int
    let sha256: String
    let width: Int
    let height: Int
    let frameCount: Int
    let animated: Bool
    let previewFilename: String

    func validate() throws {
        guard AvatarDecorationSelection.isValidID(id), !title.isEmpty, title.count <= 160,
              byteCount > 0, byteCount <= 6 * 1_024 * 1_024,
              sha256.utf8.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (1...1_024).contains(width), (1...1_024).contains(height), (1...360).contains(frameCount),
              width * height * frameCount <= 24_000_000, animated == (frameCount > 1),
              previewFilename == "Previews/" + id + ".png" else { throw AvatarDecorationError.invalidCatalog }
    }
}

struct AvatarDecorationCatalog: Sendable {
    let entries: [AvatarDecorationEntry]
    let directory: URL?
    private let byID: [String: AvatarDecorationEntry]
    static let bundled: Self = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "AvatarDecorations") else {
            return Self(entries: [], directory: nil)
        }
        return (try? load(directory: url.deletingLastPathComponent())) ?? Self(entries: [], directory: nil)
    }()
    init(entries: [AvatarDecorationEntry], directory: URL?) {
        self.entries = entries; self.directory = directory
        byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    static func load(directory: URL) throws -> Self {
        struct Manifest: Decodable { let version: Int; let entries: [AvatarDecorationEntry] }
        let data = try Data(contentsOf: directory.appendingPathComponent("catalog.json"))
        guard data.count <= 1_024 * 1_024 else { throw AvatarDecorationError.invalidCatalog }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.version == 1, manifest.entries.count <= 1_000,
              Set(manifest.entries.map(\.id)).count == manifest.entries.count else { throw AvatarDecorationError.invalidCatalog }
        for entry in manifest.entries { try entry.validate() }
        return Self(entries: manifest.entries, directory: directory)
    }
    func entry(for id: String?) -> AvatarDecorationEntry? { id.flatMap { byID[$0] } }
    func previewURL(for entry: AvatarDecorationEntry) -> URL? { directory?.appendingPathComponent(entry.previewFilename) }
}

enum AvatarDecorationPreview: Equatable {
    case stored
    case selection(String?)
}

enum AvatarDecorationDecoder {
    static func validate(_ data: Data, entry: AvatarDecorationEntry) throws {
        try entry.validate()
        guard data.count == entry.byteCount,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == entry.sha256 else { throw AvatarDecorationError.invalidAsset }
    }
    static func decode(_ data: Data, entry: AvatarDecorationEntry) throws -> ProfileAvatarImage {
        try validate(data, entry: entry)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) == entry.frameCount else { throw AvatarDecorationError.invalidAsset }
        let root = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let sequence = root[kCGImagePropertyPNGDictionary] as? [CFString: Any] ?? [:]
        var frames: [CGImage] = [], durations: [TimeInterval] = [], pixels = 0
        let thumbnailDimension = max(1, min(192, Int(sqrt(8_000_000.0 / Double(entry.frameCount)))))
        for index in 0..<entry.frameCount {
            try Task.checkCancellation()
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0, width <= entry.width, height <= entry.height,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, index, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: thumbnailDimension,
                    kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw AvatarDecorationError.invalidAsset }
            pixels += image.width * image.height
            guard image.width <= 192, image.height <= 192, pixels <= 8_000_000 else { throw AvatarDecorationError.invalidAsset }
            let pngProperties = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] ?? [:]
            let delay = (pngProperties[kCGImagePropertyAPNGUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (pngProperties[kCGImagePropertyAPNGDelayTime] as? NSNumber)?.doubleValue ?? 0.1
            durations.append(delay.isFinite && delay > 0 ? max(1.0 / 120, min(10, delay)) : 0.1)
            frames.append(image)
        }
        return ProfileAvatarImage(data: data, typeIdentifier: UTType.png.identifier, frames: frames, durations: durations,
            width: entry.width, height: entry.height, loopCount: max(0, (sequence[kCGImagePropertyAPNGLoopCount] as? NSNumber)?.intValue ?? 0))
    }
}
