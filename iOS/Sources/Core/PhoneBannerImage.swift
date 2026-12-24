import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PhoneBannerError: LocalizedError, Equatable {
    case unsupportedImage, invalidImage, tooLarge, excessivePixels, tooManyFrames, fileAccess, superseded

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: "Choose a PNG, JPEG, HEIC, or GIF image."
        case .invalidImage: "This image could not be read. Your current banner has been kept."
        case .tooLarge: "Choose a banner smaller than 5 MB."
        case .excessivePixels: "Choose an image no larger than 8,192 pixels on either side and 24 megapixels."
        case .tooManyFrames: "Choose an animation with no more than 120 frames."
        case .fileAccess: "The selected image could not be opened. Your current banner has been kept."
        case .superseded: "A newer banner change has already been applied."
        }
    }
}

struct PhoneBannerLimits: Sendable {
    var maximumBytes = 5 * 1_024 * 1_024
    var maximumDimension = 8_192
    var maximumSourcePixels = 24_000_000
    var maximumFrames = 120
    var thumbnailDimension = 1_400
}

/// Only a bounded, orientation-correct still is used as the presentation surface.
struct PhoneBannerImage: @unchecked Sendable {
    let id = UUID()
    let cgImage: CGImage
}

enum PhoneBannerDecoder {
    static func decode(_ data: Data, limits: PhoneBannerLimits = .init()) throws -> PhoneBannerImage {
        guard !data.isEmpty else { throw PhoneBannerError.invalidImage }
        guard data.count <= limits.maximumBytes else { throw PhoneBannerError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier),
              [UTType.png, .jpeg, .heic, .heif, .gif].contains(where: { type.conforms(to: $0) }) else {
            throw PhoneBannerError.unsupportedImage
        }
        // ImageIO may recover a truncated PNG. Require the complete container before accepting it.
        if type.conforms(to: .png), !completePNG(data) { throw PhoneBannerError.invalidImage }
        if type.conforms(to: .gif), !completeGIF(data) { throw PhoneBannerError.invalidImage }
        if type.conforms(to: .jpeg), !data.suffix(2).elementsEqual([0xff, 0xd9]) { throw PhoneBannerError.invalidImage }
        guard CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0 else {
            throw PhoneBannerError.invalidImage
        }
        guard CGImageSourceGetCount(source) <= limits.maximumFrames else { throw PhoneBannerError.tooManyFrames }
        // HEIC can contain auxiliary images; banners display the primary still.
        let index = (type.conforms(to: .gif) || type.conforms(to: .png)) ? 0 : CGImageSourceGetPrimaryImageIndex(source)
        guard index >= 0, index < CGImageSourceGetCount(source),
              let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let frameWidth = positiveInteger(frame[kCGImagePropertyPixelWidth]),
              let frameHeight = positiveInteger(frame[kCGImagePropertyPixelHeight]) else { throw PhoneBannerError.invalidImage }
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let sequence = (properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            ?? (properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
        // A logical GIF/APNG canvas may be larger than its first delta frame.
        let width = max(frameWidth, positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelWidth])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelWidth])
            ?? positiveInteger(properties[kCGImagePropertyPixelWidth]) ?? 0)
        let height = max(frameHeight, positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelHeight])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelHeight])
            ?? positiveInteger(properties[kCGImagePropertyPixelHeight]) ?? 0)
        guard width <= limits.maximumDimension, height <= limits.maximumDimension,
              height <= limits.maximumSourcePixels, width <= limits.maximumSourcePixels / height else {
            throw PhoneBannerError.excessivePixels
        }
        let maximumThumbnail = max(1, min(limits.thumbnailDimension, 1_400))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumThumbnail,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              image.width > 0, image.height > 0,
              image.width <= maximumThumbnail, image.height <= maximumThumbnail else {
            throw PhoneBannerError.invalidImage
        }
        return PhoneBannerImage(cgImage: image)
    }

    /// A Photos/Files URL is read while its temporary permission is valid; no plaintext copy is retained.
    static func readFile(at url: URL, limits: PhoneBannerLimits = .init()) throws -> Data {
        guard url.isFileURL else { throw PhoneBannerError.fileAccess }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw PhoneBannerError.fileAccess }
            guard let size = values.fileSize, size >= 0, size <= limits.maximumBytes else { throw PhoneBannerError.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limits.maximumBytes + 1) ?? Data()
            guard data.count <= limits.maximumBytes else { throw PhoneBannerError.tooLarge }
            return data
        } catch let error as PhoneBannerError { throw error }
        catch { throw PhoneBannerError.fileAccess }
    }

    private static func completePNG(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 20, bytes.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]) else { return false }
        var offset = 8
        while offset <= bytes.count - 12 {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length <= bytes.count - offset - 12 else { return false }
            let isEnd = bytes[(offset + 4)..<(offset + 8)].elementsEqual([73, 69, 78, 68])
            offset += length + 12
            if isEnd { return length == 0 && offset == bytes.count }
        }
        return false
    }

    private static func completeGIF(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 14,
              bytes.prefix(6).elementsEqual(Array("GIF87a".utf8)) || bytes.prefix(6).elementsEqual(Array("GIF89a".utf8)) else { return false }
        var offset = 13
        if bytes[10] & 0x80 != 0 {
            let tableBytes = 3 << (Int(bytes[10] & 7) + 1)
            guard tableBytes <= bytes.count - offset else { return false }
            offset += tableBytes
        }
        while offset < bytes.count {
            switch bytes[offset] {
            case 0x3b: return offset + 1 == bytes.count
            case 0x21:
                guard bytes.count - offset >= 2 else { return false }
                offset += 2 // Extension introducer and label, followed by its sub-blocks.
            case 0x2c:
                guard bytes.count - offset >= 10 else { return false }
                let packed = bytes[offset + 9]
                offset += 10
                if packed & 0x80 != 0 {
                    let tableBytes = 3 << (Int(packed & 7) + 1)
                    guard tableBytes <= bytes.count - offset else { return false }
                    offset += tableBytes
                }
                guard offset < bytes.count else { return false }
                offset += 1 // LZW minimum code size, followed by image data sub-blocks.
            default: return false
            }
            var terminated = false
            while offset < bytes.count {
                let length = Int(bytes[offset]); offset += 1
                guard length <= bytes.count - offset else { return false }
                offset += length
                if length == 0 { terminated = true; break }
            }
            guard terminated else { return false }
        }
        return false
    }

    private static func positiveInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value > 0, value < Double(Int.max), value.rounded(.down) == value else { return nil }
        return Int(value)
    }
}
