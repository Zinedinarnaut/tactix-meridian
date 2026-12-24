import AppKit
import Testing
@testable import Atlas

@Suite("Native window control coordinates")
@MainActor
struct WindowChromeTests {
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    @Test("Header centers convert correctly into flipped native titlebar coordinates")
    func flippedTitlebar() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let header = FlippedView(frame: NSRect(x: 0, y: 656, width: 1000, height: 44))
        let titlebar = FlippedView(frame: NSRect(x: 0, y: 672, width: 1000, height: 28))
        root.addSubview(header); root.addSubview(titlebar)
        let frame = WindowControlGeometry.frame(size: NSSize(width: 14, height: 14), leading: 16, anchor: header, parent: titlebar)
        // The former parent.height-based formula produced y=-1 here.
        #expect(frame == NSRect(x: 16, y: 15, width: 14, height: 14))
        #expect(header.convert(NSPoint(x: frame.midX, y: frame.midY), from: titlebar) == NSPoint(x: 23, y: 22))
    }

    @Test("Controls stay centered through resized and nested unflipped titlebar parents")
    func resizedNestedCoordinates() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
        let content = FlippedView(frame: root.bounds)
        let header = FlippedView(frame: NSRect(x: 0, y: 0, width: 1200, height: 44))
        let titlebar = NSView(frame: NSRect(x: 4, y: 660, width: 1192, height: 40))
        root.addSubview(content); content.addSubview(header); root.addSubview(titlebar)
        for height in [CGFloat(700), 950, 620] {
            root.setFrameSize(NSSize(width: 1200, height: height))
            content.frame = root.bounds
            titlebar.frame.origin.y = height - 40
            for leading in WindowChromeMetrics.buttonLeading {
                let frame = WindowControlGeometry.frame(size: NSSize(width: 14, height: 14), leading: leading, anchor: header, parent: titlebar)
                let center = header.convert(NSPoint(x: frame.midX, y: frame.midY), from: titlebar)
                #expect(center == NSPoint(x: leading + 7, y: 22))
            }
        }
    }

    @Test("Nonzero header bounds and native button sizes retain the correct visual origin")
    func boundsAndNativeSizes() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        let header = FlippedView(frame: NSRect(x: 0, y: 606, width: 900, height: 44))
        header.bounds.origin = NSPoint(x: 5, y: 8)
        root.addSubview(header)
        let size = NSSize(width: 16, height: 16)
        let frame = WindowControlGeometry.frame(size: size, leading: 56, anchor: header, parent: root)
        let center = header.convert(NSPoint(x: frame.midX, y: frame.midY), from: root)
        #expect(frame.size == size)
        #expect(center == NSPoint(x: 69, y: 30))
        #expect(WindowChromeMetrics.reservedLeading > 56 + size.width)
    }
}
