import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ProfileBannerError: LocalizedError, Equatable {
    case unsupportedImage, invalidImage, tooLarge, tooManyFrames, excessivePixels, fileAccess, superseded

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: "Choose a PNG, JPEG, HEIC, or GIF image."
        case .invalidImage: "This banner could not be decoded completely. Your current banner has been kept."
        case .tooLarge: "Choose a banner up to 100 MB and no wider or taller than 16,384 pixels."
        case .tooManyFrames: "Choose an image with no more than 120 frames. Only its first frame is used for the banner."
        case .excessivePixels: "Choose a banner with up to 100 megapixels."
        case .fileAccess: "The selected image could not be read. Your current banner has been kept."
        case .superseded: "A newer profile banner change has already been applied."
        }
    }
}

struct ProfileBannerLimits: Sendable {
    var maximumBytes = 100 * 1_024 * 1_024
    var maximumDimension = 16_384
    var maximumFrames = 120
    var maximumSourcePixels = 100_000_000
    var thumbnailDimension = 1_400

    // Existing account clients expect a bounded record. Never relax limits
    // for a download just because a user can pick a larger local file.
    static let stored = Self(maximumBytes: 5 * 1_024 * 1_024,
                             maximumDimension: 8_192, maximumSourcePixels: 24_000_000)

    func validate(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw ProfileBannerError.invalidImage }
        guard width <= maximumDimension, height <= maximumDimension else { throw ProfileBannerError.tooLarge }
        guard width <= maximumSourcePixels / height else { throw ProfileBannerError.excessivePixels }
    }
}

/// Banners use a single orientation-correct cover thumbnail, including for GIF/APNG.
/// The stored bytes are the original when compatible, otherwise a smaller still.
struct ProfileBannerImage: @unchecked Sendable {
    let id = UUID()
    let data: Data
    let typeIdentifier: String
    let cgImage: CGImage
    let width: Int
    let height: Int
}

enum ProfileBannerDecoder {
    static func readFile(at url: URL, limits: ProfileBannerLimits = .init()) throws -> Data {
        guard url.isFileURL else { throw ProfileBannerError.fileAccess }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw ProfileBannerError.fileAccess }
            guard let size = values.fileSize, size <= limits.maximumBytes else { throw ProfileBannerError.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limits.maximumBytes + 1) ?? Data()
            guard data.count <= limits.maximumBytes else { throw ProfileBannerError.tooLarge }
            return data
        } catch let error as ProfileBannerError { throw error }
        catch { throw ProfileBannerError.fileAccess }
    }

    static func prepareImport(_ data: Data) throws -> ProfileBannerImage {
        try decode(data, limits: .init(), importing: true)
    }

    static func decode(_ data: Data, limits: ProfileBannerLimits = .init()) throws -> ProfileBannerImage {
        try decode(data, limits: limits, importing: false)
    }

    private static func decode(_ data: Data, limits: ProfileBannerLimits, importing: Bool) throws -> ProfileBannerImage {
        guard !data.isEmpty else { throw ProfileBannerError.invalidImage }
        guard data.count <= limits.maximumBytes else { throw ProfileBannerError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              [UTType.png, .jpeg, .gif, .heic, .heif].contains(where: { type.conforms(to: $0) }) else {
            throw ProfileBannerError.unsupportedImage
        }
        // ImageIO can report complete and recover an image whose terminal container bytes are missing.
        if type.conforms(to: .png), !data.withUnsafeBytes(completePNG) { throw ProfileBannerError.invalidImage }
        if type.conforms(to: .gif) {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard completeGIF(bytes) else { throw ProfileBannerError.invalidImage }
                // ImageIO may reject a huge logical screen before exposing its dimensions.
                try limits.validate(width: Int(bytes[6]) | Int(bytes[7]) << 8,
                                    height: Int(bytes[8]) | Int(bytes[9]) << 8)
            }
        }
        if type.conforms(to: .jpeg), !data.suffix(2).elementsEqual([0xff, 0xd9]) { throw ProfileBannerError.invalidImage }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw ProfileBannerError.invalidImage }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw ProfileBannerError.invalidImage }
        guard count <= limits.maximumFrames else { throw ProfileBannerError.tooManyFrames }
        // HEIC can contain an auxiliary image before its primary still image.
        let index = (type.conforms(to: .gif) || type.conforms(to: .png)) ? 0 : CGImageSourceGetPrimaryImageIndex(source)
        guard index >= 0, index < count,
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let frameWidth = positiveInteger(frame[kCGImagePropertyPixelWidth]),
              let frameHeight = positiveInteger(frame[kCGImagePropertyPixelHeight]) else { throw ProfileBannerError.invalidImage }
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let sequence = (properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            ?? (properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
        // A GIF/APNG logical canvas may be much larger than its first delta frame.
        let width = max(frameWidth, positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelWidth])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelWidth])
            ?? positiveInteger(properties[kCGImagePropertyPixelWidth]) ?? 0)
        let height = max(frameHeight, positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelHeight])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelHeight])
            ?? positiveInteger(properties[kCGImagePropertyPixelHeight]) ?? 0)
        try limits.validate(width: width, height: height)
        let stored = ProfileBannerLimits.stored
        let optimize = importing && (data.count > stored.maximumBytes ||
            max(width, height) > stored.maximumDimension || width * height > stored.maximumSourcePixels)
        // Ask ImageIO for a bounded, oriented still directly. Never create a full-resolution bitmap here.
        let maximumThumbnail = optimize ? 3_072 : max(1, min(limits.thumbnailDimension, 1_400))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumThumbnail,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              image.width > 0, image.height > 0,
              image.width <= maximumThumbnail, image.height <= maximumThumbnail else { throw ProfileBannerError.invalidImage }
        if optimize {
            // Validate and render the exact bytes that the other devices will receive.
            return try decode(coverData(from: image), limits: stored)
        }
        return ProfileBannerImage(data: data, typeIdentifier: identifier, cgImage: image, width: width, height: height)
    }

    private static func coverData(from image: CGImage) throws -> Data {
        let alpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = alpha ? UTType.png : .jpeg
        let bitmap = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ProfileBannerError.invalidImage }
        // Keep transparency when scaling artwork for light and dark appearances.
        // A 1,024px square at 8 bits per channel fits the record even with incompressible pixels.
        for edge in [3_072, 2_048, 1_400, 1_024] {
            let scale = min(1, CGFloat(edge) / CGFloat(max(image.width, image.height)))
            let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
            let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
            let data: Data? = autoreleasepool {
                let bytes = NSMutableData()
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: space, bitmapInfo: bitmap.rawValue),
                    let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { return nil }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let still = context.makeImage() else { return nil }
                let options: [CFString: Any] = alpha ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.94]
                CGImageDestinationAddImage(destination, still, options as CFDictionary)
                guard CGImageDestinationFinalize(destination), bytes.length <= ProfileBannerLimits.stored.maximumBytes else { return nil }
                return bytes as Data
            }
            if let data { return data }
        }
        throw ProfileBannerError.invalidImage
    }

    private static func completePNG(_ bytes: UnsafeRawBufferPointer) -> Bool {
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

    /// Walk bounded GIF blocks so a compressed pixel equal to 0x3b cannot masquerade as the trailer.
    private static func completeGIF(_ bytes: UnsafeRawBufferPointer) -> Bool {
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
        guard value.isFinite, value >= 1, value < Double(Int.max), value.rounded() == value else { return nil }
        return Int(value)
    }
}
