#!/usr/bin/env swift
import CryptoKit
import Foundation
import ImageIO

// Media-only import. Original APNG files remain untouched and are served separately.
guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: swift prepare_avatar_decorations.swift SOURCE_DIRECTORY OUTPUT_DIRECTORY")
}
let input = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let previews = output.appendingPathComponent("Previews", isDirectory: true)
try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
var entries: [[String: Any]] = []
for file in try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil).filter({ $0.pathExtension.lowercased() == "png" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
    let id = file.deletingPathExtension().lastPathComponent
    guard !id.isEmpty, id.count <= 128, id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { fatalError("Invalid decoration ID") }
    let data = try Data(contentsOf: file)
    guard data.count <= 6 * 1_024 * 1_024,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetStatus(source) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 128,
              kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          let destination = CGImageDestinationCreateWithURL(previews.appendingPathComponent(id + ".png") as CFURL, "public.png" as CFString, 1, nil) else { fatalError("Invalid decoration media: " + id) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write preview: " + id) }
    let count = CGImageSourceGetCount(source)
    entries.append(["id": id, "title": id.replacingOccurrences(of: "_", with: " ").capitalized,
        "byteCount": data.count, "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        "width": width, "height": height, "frameCount": count, "animated": count > 1,
        "previewFilename": "Previews/" + id + ".png"])
}
let manifest = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries], options: [.prettyPrinted, .sortedKeys])
try manifest.write(to: output.appendingPathComponent("catalog.json"), options: .atomic)
let previewBytes = try FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: [.fileSizeKey]).reduce(0) { total, url in total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
print("Prepared \(entries.count) static previews; \(previewBytes) bytes plus \(manifest.count)-byte manifest. Originals unchanged.")
