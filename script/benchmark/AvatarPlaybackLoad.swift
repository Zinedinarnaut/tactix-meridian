// A separate process keeps Chromium, real profile data and other browser views
// out of the run-loop and CPU counters. Run only on an interactive Retina Mac.
import AppKit

@main @MainActor
enum AvatarPlaybackLoad {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { fputs("Playback measurement interrupted: \(error)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func asset(side: Int, rate: Double) throws -> ProfileAvatarImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ProfileAvatarError.invalidImage
        }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let pictures = try (0..<60).map { i -> CGImage in
            let phase = Double(i) / 60, width = Double(side)
            context.clear(bounds)
            context.setFillColor(NSColor(hue: phase, saturation: 0.6, brightness: 0.92, alpha: 0.75).cgColor)
            context.fillEllipse(in: bounds)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: width * (0.44 + cos(phase * 2 * .pi) * 0.35),
                                           y: width * (0.44 + sin(phase * 2 * .pi) * 0.35),
                                           width: width * 0.12, height: width * 0.12))
            guard let frame = context.makeImage() else { throw ProfileAvatarError.invalidImage }
            return frame
        }
        return ProfileAvatarImage(data: Data(), typeIdentifier: "public.png", frames: pictures,
                                  durations: Array(repeating: 1 / rate, count: 60), width: side, height: side, loopCount: 0)
    }

    static func cpuMS() -> Double {
        var info = rusage()
        getrusage(RUSAGE_SELF, &info)
        return Double(info.ru_utime.tv_sec + info.ru_stime.tv_sec) * 1_000 + Double(info.ru_utime.tv_usec + info.ru_stime.tv_usec) / 1_000
    }

    static func content(_ view: NSView) -> AnyObject? {
        let layer = view.layer?.sublayers?.first(where: { $0.animation(forKey: "atlas.frames") != nil }) ?? view.layer
        return (layer?.presentation()?.contents ?? layer?.contents) as AnyObject?
    }

    enum Failure: Error { case unavailable, occluded, noMotion }

    static func run() async throws {
        guard let screen = NSScreen.main else { throw Failure.unavailable }
        let window = NSPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 5, y: screen.visibleFrame.minY + 5, width: 36, height: 36),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.alphaValue = 0.08
        window.animationBehavior = .none
        let icon = ProfileAvatarPlaybackView(frame: NSRect(x: 3.5, y: 3.5, width: 29, height: 29))
        let decoration = ProfileAvatarPlaybackView(frame: NSRect(x: 0.5, y: 0.5, width: 35, height: 35))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        window.contentView = host
        host.addSubview(icon)
        host.addSubview(decoration)
        window.orderFrontRegardless()
        defer { icon.stop(); decoration.stop(); window.orderOut(nil); window.close() }
        let a = try asset(side: 256, rate: 20), b = try asset(side: 192, rate: 60)
        try await Task.sleep(for: .milliseconds(120))
        guard window.occlusionState.contains(.visible), window.backingScaleFactor == 2 else { throw Failure.occluded }
        icon.configure(image: a, reduceMotion: false, playAnimatedImages: true)
        decoration.configure(image: b, reduceMotion: false, playAnimatedImages: true)
        try await Task.sleep(for: .milliseconds(650))
        let before = [content(icon), content(decoration)]
        try await Task.sleep(for: .milliseconds(135))
        guard content(icon) !== before[0], content(decoration) !== before[1] else { throw Failure.noMotion }

        var wakeups = 0
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in wakeups += 1 }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let cpuStart = cpuMS(), start = CACurrentMediaTime()
        try await Task.sleep(for: .seconds(3))
        let cpu = cpuMS() - cpuStart, elapsed = CACurrentMediaTime() - start
        guard window.occlusionState.contains(.visible) else { throw Failure.occluded }
        print(String(format: "Main run-loop wakes/s %.4f, process CPU ms/s %.4f, seconds %.5f", Double(wakeups) / elapsed, cpu / elapsed, elapsed))
    }
}
