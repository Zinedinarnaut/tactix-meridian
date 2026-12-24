import AppKit

enum ProfileAvatarPlaybackPolicy {
    static func shouldPlay(frameCount: Int, reduceMotion: Bool, playAnimatedImages: Bool, visible: Bool) -> Bool {
        frameCount > 1 && !reduceMotion && playAnimatedImages && visible
    }
}

/// Discrete keyframes require one more boundary than there are frames.
/// Keep the exact frame durations, including the last frame of each loop.
struct AvatarPlaybackTimeline {
    let duration: TimeInterval
    let boundaries: [TimeInterval]
    let loops: Int

    init?(_ image: ProfileAvatarImage) {
        guard image.frames.count > 1, image.durations.count == image.frames.count,
              image.durations.allSatisfy({ $0.isFinite && $0 > 0 }), image.loopCount >= 0 else { return nil }
        var times: [TimeInterval] = [0]
        for delay in image.durations { times.append((times.last ?? 0) + delay) }
        guard let total = times.last, total.isFinite else { return nil }
        duration = total
        boundaries = times
        loops = image.loopCount
    }

    func finished(at elapsed: TimeInterval) -> Bool { loops > 0 && elapsed >= duration * Double(loops) }

    func index(at elapsed: TimeInterval) -> Int {
        guard !finished(at: elapsed) else { return boundaries.count - 2 }
        let time = elapsed.truncatingRemainder(dividingBy: duration)
        return boundaries.lastIndex(where: { $0 <= time }) ?? 0
    }

    func animation(frames: [CGImage], begin: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.calculationMode = .discrete
        animation.keyTimes = boundaries.map { NSNumber(value: $0 / duration) }
        animation.duration = duration
        animation.repeatCount = loops == 0 ? .infinity : Float(loops)
        animation.beginTime = begin
        return animation
    }
}

@MainActor final class ProfileAvatarPlaybackView: NSView {
    private let artwork = CALayer()
    private var image: ProfileAvatarImage?
    private var timeline: AvatarPlaybackTimeline?
    private var reduceMotion = false
    private var playAnimatedImages = true
    private var preparation: Task<Void, Never>?
    private var playbackSide: Int?
    private var elapsed: TimeInterval = 0
    private var startedAt: CFTimeInterval?
    private var observers: [NSObjectProtocol] = []
    private let accelerated: Bool

    override init(frame frameRect: NSRect) {
        let preferences = UserDefaults.standard
        accelerated = preferences.object(forKey: "Atlas.hardwareAcceleration") == nil || preferences.bool(forKey: "Atlas.hardwareAcceleration")
        super.init(frame: frameRect)
        wantsLayer = true
        artwork.contentsGravity = .resizeAspectFill
        artwork.masksToBounds = true
        artwork.frame = bounds
        layer?.addSublayer(artwork)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }

    func configure(image: ProfileAvatarImage, reduceMotion: Bool, playAnimatedImages: Bool) {
        if self.image?.id != image.id {
            pause()
            self.image = image
            timeline = AvatarPlaybackTimeline(image)
            observeVisibility()
            elapsed = 0
            displayStill(image.frames.first)
        }
        self.reduceMotion = reduceMotion
        self.playAnimatedImages = playAnimatedImages
        refreshPlayback()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork.frame = bounds
        CATransaction.commit()
        refreshPlayback()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refreshPlayback() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); observeVisibility(); refreshPlayback() }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); observeVisibility(); refreshPlayback() }
    override func viewDidHide() { super.viewDidHide(); pause() }
    override func viewDidUnhide() { super.viewDidUnhide(); refreshPlayback() }

    func stop() {
        pause()
        removeObservers()
        image = nil
        timeline = nil
        displayStill(nil)
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private func observeVisibility() {
        removeObservers()
        guard let window, timeline != nil else { return }
        func observe(_ name: Notification.Name, on object: AnyObject) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPlayback() }
            })
        }
        for event in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                      NSWindow.didDeminiaturizeNotification, NSWindow.didExposeNotification] {
            observe(event, on: window)
        }
        // Only this avatar's enclosing scroll views can change its clipping.
        var parent = superview
        while let view = parent {
            if let clip = view as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                observe(NSView.boundsDidChangeNotification, on: clip)
            }
            parent = view.superview
        }
    }

    private var visibleForPlayback: Bool {
        guard let window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        return !bounds.isEmpty && !visibleRect.isEmpty && visibleRect.intersects(bounds)
    }

    private func displayStill(_ frame: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork.contents = frame
        CATransaction.commit()
    }

    private func pause() {
        preparation?.cancel()
        preparation = nil
        playbackSide = nil
        guard let startedAt, let image, let timeline else { return }
        elapsed = max(0, artwork.convertTime(CACurrentMediaTime(), from: nil) - startedAt)
        self.startedAt = nil
        artwork.removeAnimation(forKey: "atlas.frames")
        displayStill(image.frames[timeline.index(at: elapsed)])
    }

    private func refreshPlayback() {
        guard let image, let timeline else { return }
        guard ProfileAvatarPlaybackPolicy.shouldPlay(frameCount: image.frames.count, reduceMotion: reduceMotion,
            playAnimatedImages: playAnimatedImages, visible: visibleForPlayback) else {
            pause()
            if reduceMotion || !playAnimatedImages {
                elapsed = 0
                displayStill(image.frames.first)
            }
            return
        }
        let pixels = convertToBacking(bounds).size
        let side = abs(pixels.width - pixels.height) <= 1 ? Int(ceil(max(pixels.width, pixels.height))) : 0
        guard side != playbackSide else { return }
        pause()
        guard !timeline.finished(at: elapsed) else { return }
        playbackSide = side
        guard let plan = AvatarFramePlan(frames: image.frames, side: side, accelerated: accelerated) else {
            play(image.frames)
            return
        }
        preparation = Task { [weak self] in
            let clip = await MetalAvatarFrames.shared.prepare(image.frames, plan: plan)
            guard !Task.isCancelled, let self, self.image?.id == image.id, self.playbackSide == side else { return }
            self.preparation = nil
            guard self.visibleForPlayback else { self.pause(); return }
            self.play(clip?.frames ?? image.frames)
        }
    }

    private func play(_ frames: [CGImage]) {
        guard let timeline else { return }
        let begin = artwork.convertTime(CACurrentMediaTime(), from: nil) - elapsed
        startedAt = begin
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork.contents = timeline.loops == 0 ? frames.first : frames.last
        if timeline.loops > 0 {
            // Without a completion request a quiescent layer can retain its
            // expired keyframes until its next transaction. Release the clip
            // once, preserving the last frame and ignoring replaced animations.
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.startedAt == begin else { return }
                    self.startedAt = nil
                    self.elapsed = timeline.duration * Double(timeline.loops)
                    self.artwork.removeAnimation(forKey: "atlas.frames")
                }
            }
        }
        artwork.add(timeline.animation(frames: frames, begin: begin), forKey: "atlas.frames")
        CATransaction.commit()
    }
}
