import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The input is a fresh Chromium viewport JPEG. Re-encode the raster alone,
/// with no source metadata, before making it available to the model.
enum DotPageVisual {
    static func jpeg(_ data: Data) -> Data? {
        guard (4...5_242_880).contains(data.count), data.starts(with: [0xff, 0xd8]),
              data.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 64_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(1_440, max(width, height))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              max(image.width, image.height) <= 1_440 else { return nil }
        for quality in [0.85, 0.65] {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                buffer, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination), (1...2_000_000).contains(buffer.length) {
                return buffer as Data
            }
        }
        return nil
    }
}
