import SwiftUI

/// Keep the Mac icon's inset and rounded plate separate from the square iPhone artwork.
@main
enum RenderMacIcon {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2,
              let source = Bundle.main.url(forResource: "AtlasMark", withExtension: "png"),
              let mark = NSImage(contentsOf: source), mark.isValid, mark.size.width == mark.size.height
        else { throw CocoaError(.fileReadCorruptFile) }

        let side: CGFloat = 864
        let plate = AtlasBrandMark(size: side)
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.23, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 3)
            }
            .frame(width: 1024, height: 1024)
        let renderer = ImageRenderer(content: plate)
        renderer.scale = 1
        guard let bitmap = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
    }
}
