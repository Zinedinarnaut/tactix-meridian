// Run with the production playback view in a separate AppKit event loop.
// A tiny nonactivating panel displays only generated solid-color artwork.
import AppKit
import Metal

@main @MainActor
enum AvatarPlaybackCheck {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await run()
                print("PASS native avatar playback")
                exit(0)
            } catch {
                fputs("Playback check failed: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        guard let screen = NSScreen.main, let device = MTLCreateSystemDefaultDevice() else {
            throw Failure(description: "An interactive Metal-capable desktop is required")
        }
        let window = NSPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 4, y: screen.visibleFrame.minY + 4, width: 40, height: 40),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.alphaValue = 0.08
        window.animationBehavior = .none
        let view = ProfileAvatarPlaybackView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        window.contentView = view
        defer { view.stop(); window.orderOut(nil); window.close() }
        window.orderFrontRegardless()

        guard let context = CGContext(data: nil, width: 192, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(description: "Cannot create a synthetic image") }
        let frames = try [NSColor.red, .green, .blue].map { color -> CGImage in
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
            guard let result = context.makeImage() else { throw Failure(description: "Image creation failed") }
            return result
        }
        func asset(_ frames: [CGImage], _ durations: [Double], loops: Int = 0) -> ProfileAvatarImage {
            ProfileAvatarImage(data: Data(), typeIdentifier: "public.png", frames: frames, durations: durations,
                               width: 192, height: 192, loopCount: loops)
        }
        func configure(_ value: ProfileAvatarImage, reduce: Bool = false, animate: Bool = true) {
            view.configure(image: value, reduceMotion: reduce, playAnimatedImages: animate)
        }
        func playingLayer() -> CALayer? {
            view.layer?.sublayers?.first { $0.animation(forKey: "atlas.frames") != nil }
        }
        func awaitPlayback() async throws -> CALayer {
            for _ in 0..<100 {
                if let layer = playingLayer() { return layer }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Failure(description: "Expected a visible animation")
        }
        let image = asset(frames, [0.10, 0.125, 0.15])
        configure(image)
        let layer = try await awaitPlayback()
        guard let animation = layer.animation(forKey: "atlas.frames") as? CAKeyframeAnimation,
              let values = animation.values as? [CGImage], values.count == 3 else { throw Failure(description: "Missing frames") }
        let accelerated = CommandLine.arguments.last == "YES"
        let expectedWidth = accelerated && device.hasUnifiedMemory && device.supportsFamily(.apple4)
            ? Int(ceil(40 * window.backingScaleFactor)) : 192
        guard values.allSatisfy({ $0.width == expectedWidth }) else { throw Failure(description: "Unexpected backing size") }
        var seen = Set<ObjectIdentifier>()
        for _ in 0..<42 {
            if let content = layer.presentation()?.contents { seen.insert(ObjectIdentifier(content as AnyObject)) }
            try await Task.sleep(for: .milliseconds(14))
        }
        print("Observed \(seen.count) presentation frames at \(expectedWidth) px")
        guard seen.count == 3 else { throw Failure(description: "Expected all three distinct playback frames") }
        window.orderOut(nil)
        for _ in 0..<50 {
            if playingLayer() == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard playingLayer() == nil else { throw Failure(description: "Occluded playback was not paused") }
        window.orderFrontRegardless()
        _ = try await awaitPlayback()
        view.isHidden = true
        guard playingLayer() == nil else { throw Failure(description: "Hidden view was animated") }
        view.isHidden = false
        _ = try await awaitPlayback()
        configure(image, reduce: true)
        guard playingLayer() == nil else { throw Failure(description: "Reduce Motion was ignored") }
        configure(image, animate: false)
        guard playingLayer() == nil else { throw Failure(description: "Play Animated Images was ignored") }
        configure(image)
        configure(asset([frames[1]], [0.1]))
        try await Task.sleep(for: .milliseconds(80))
        guard playingLayer() == nil, (layer.contents as AnyObject?) === frames[1] else { throw Failure(description: "Stale frame after replacement") }
        configure(asset(frames, [0.06, 0.05, 0.08], loops: 1))
        _ = try await awaitPlayback()
        guard let once = layer.animation(forKey: "atlas.frames") as? CAKeyframeAnimation,
              let ordered = once.values as? [CGImage], let last = ordered.last else { throw Failure(description: "Missing finite clip") }
        // Allow delivery of the Core Animation completion transaction.
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(20))
            if playingLayer() == nil { break }
        }
        guard playingLayer() == nil, (layer.contents as AnyObject?) === last else {
            throw Failure(description: "Finite animation not settled. Attached \(playingLayer() != nil), final model \((layer.contents as AnyObject?) === last), final presentation \((layer.presentation()?.contents as AnyObject?) === last), time \(CACurrentMediaTime()-once.beginTime)")
        }
        view.stop()
        guard layer.contents == nil else { throw Failure(description: "Stop did not clear the artwork") }
    }
}
