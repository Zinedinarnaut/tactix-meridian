import SwiftUI

struct AtlasBrandMark: View {
    var size: CGFloat = 44
    #if os(macOS)
    private static let artwork = Bundle.main.url(forResource: "AtlasMark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    #endif
    private var mark: Image {
        #if os(macOS)
        if let artwork = Self.artwork { return Image(nsImage: artwork) }
        #endif
        return Image("AtlasMark")
    }
    var body: some View {
        mark.resizable().interpolation(.high).scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The publisher's white wordmark needs the same contrast in both appearances.
struct PublisherCredit: View {
    private static let artwork: Image? = {
        guard let url = Bundle.main.url(forResource: "TACTIX-Engineering", withExtension: "png") else { return nil }
        #if os(macOS)
        return NSImage(contentsOf: url).map { Image(nsImage: $0) }
        #else
        return UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
        #endif
    }()

    var body: some View {
        if let artwork = Self.artwork {
            artwork.resizable().interpolation(.high).scaledToFit()
                .frame(width: 176).fixedSize(horizontal: false, vertical: true)
                // Trim only the extra vertical padding in the transparent artwork.
                .frame(height: 46).clipped()
                .background(Color(red: 0.085, green: 0.10, blue: 0.12),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityLabel("Published by TACTIX Engineering")
        } else {
            Text("By TACTIX Engineering").font(.caption).foregroundStyle(.secondary)
        }
    }

    #if os(macOS)
    @MainActor static func showAbout() {
        let renderer = ImageRenderer(content: PublisherCredit())
        renderer.scale = 2
        guard let image = renderer.nsImage else {
            NSApp.orderFrontStandardAboutPanel()
            return
        }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
        let credits = NSMutableAttributedString(attachment: attachment)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        credits.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
    #endif
}
