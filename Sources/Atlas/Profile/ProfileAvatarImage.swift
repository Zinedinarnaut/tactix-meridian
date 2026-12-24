import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ProfileAvatarError: LocalizedError, Equatable {
    case unsupportedImage, invalidImage, tooLarge, tooManyFrames, excessivePixels, fileAccess, superseded

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: "Choose a PNG, JPEG, HEIC, GIF, or animated PNG image."
        case .invalidImage: "This image could not be decoded completely. Your current picture has been kept."
        case .tooLarge: "Choose an image smaller than 5 MB and no wider or taller than 4,096 pixels."
        case .tooManyFrames: "Choose an animation with no more than 120 frames."
        case .excessivePixels: "This image requires too much memory. Choose a smaller image or a shorter animation."
        case .fileAccess: "The selected image could not be read. Your current picture has been kept."
        case .superseded: "A newer profile picture change has already been applied."
        }
    }
}

struct ProfileAvatarLimits: Sendable {
    var maximumBytes = 5 * 1_024 * 1_024
    var maximumDimension = 4_096
    var maximumFrames = 120
    var maximumDecodedPixels = 24_000_000
    var thumbnailDimension = 256
}

/// Original bytes are retained only in memory and authenticated encrypted storage.
/// The bounded, orientation-correct thumbnails are the only playback surfaces.
struct ProfileAvatarImage: @unchecked Sendable {
    let id = UUID()
    let data: Data
    let typeIdentifier: String
    let frames: [CGImage]
    let durations: [TimeInterval]
    let width: Int
    let height: Int
    let loopCount: Int // 0 means repeat indefinitely, matching GIF/APNG metadata.
    var isAnimated: Bool { frames.count > 1 }
}

enum ProfileAvatarDecoder {
    static func decode(_ data: Data, limits: ProfileAvatarLimits = .init()) throws -> ProfileAvatarImage {
        guard !data.isEmpty else { throw ProfileAvatarError.invalidImage }
        guard data.count <= limits.maximumBytes else { throw ProfileAvatarError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              [UTType.png, .jpeg, .gif, .heic, .heif].contains(where: { type.conforms(to: $0) }) else {
            throw ProfileAvatarError.unsupportedImage
        }
        guard CGImageSourceGetStatus(source) == .statusComplete else { throw ProfileAvatarError.invalidImage }
        let sourceCount = CGImageSourceGetCount(source)
        guard sourceCount > 0 else { throw ProfileAvatarError.invalidImage }
        guard sourceCount <= limits.maximumFrames else { throw ProfileAvatarError.tooManyFrames }
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let sequence = (properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            ?? (properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
        let declaredWidth = positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelWidth])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelWidth])
            ?? positiveInteger(properties[kCGImagePropertyPixelWidth]) ?? 0
        let declaredHeight = positiveInteger(sequence[kCGImagePropertyGIFCanvasPixelHeight])
            ?? positiveInteger(sequence[kCGImagePropertyAPNGCanvasPixelHeight])
            ?? positiveInteger(properties[kCGImagePropertyPixelHeight]) ?? 0
        guard declaredWidth <= limits.maximumDimension, declaredHeight <= limits.maximumDimension else { throw ProfileAvatarError.tooLarge }
        let animatedFormat = type.conforms(to: .gif) || type.conforms(to: .png)
        // HEIC may include auxiliary/depth images. Display its primary still image.
        let indexes = animatedFormat ? Array(0..<sourceCount) : [CGImageSourceGetPrimaryImageIndex(source)]
        var metadata: [[CFString: Any]] = []
        var canvasWidth = declaredWidth, canvasHeight = declaredHeight
        for index in indexes {
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = positiveInteger(properties[kCGImagePropertyPixelWidth]),
                  let height = positiveInteger(properties[kCGImagePropertyPixelHeight]) else { throw ProfileAvatarError.invalidImage }
            guard width <= limits.maximumDimension, height <= limits.maximumDimension else { throw ProfileAvatarError.tooLarge }
            canvasWidth = max(canvasWidth, width); canvasHeight = max(canvasHeight, height)
            metadata.append(properties)
        }
        // Disposal/compositing may require a full canvas even for tiny delta frames.
        let canvasPixels = canvasWidth.multipliedReportingOverflow(by: canvasHeight)
        let allFrames = canvasPixels.partialValue.multipliedReportingOverflow(by: indexes.count)
        guard !canvasPixels.overflow, !allFrames.overflow, allFrames.partialValue <= limits.maximumDecodedPixels else { throw ProfileAvatarError.excessivePixels }
        var frames: [CGImage] = []
        var durations: [TimeInterval] = []
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(limits.thumbnailDimension, 256)),
            kCGImageSourceShouldCacheImmediately: true]
        for (offset, index) in indexes.enumerated() {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { throw ProfileAvatarError.invalidImage }
            frames.append(image)
            let properties = metadata[offset]
            let sequence = (properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
                ?? (properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
            let delay = (sequence[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (sequence[kCGImagePropertyAPNGUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (sequence[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
                ?? (sequence[kCGImagePropertyAPNGDelayTime] as? NSNumber)?.doubleValue ?? 0.1
            durations.append(delay.isFinite ? max(0.05, min(delay, 10)) : 0.1)
        }
        let loops = (sequence[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue
            ?? (sequence[kCGImagePropertyAPNGLoopCount] as? NSNumber)?.intValue ?? 0
        return ProfileAvatarImage(data: data, typeIdentifier: identifier, frames: frames, durations: durations,
            width: canvasWidth, height: canvasHeight, loopCount: max(0, loops))
    }

    private static func positiveInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 1, value < Double(Int.max), value.rounded() == value else { return nil }
        return Int(value)
    }
}
