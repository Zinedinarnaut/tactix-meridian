import SwiftUI
import UIKit

struct PhoneProfileAvatar: View {
    let userID: String?
    let displayName: String
    let size: CGFloat
    var store: PhoneAvatarStore = .shared
    var profile: BrowserProfile?
    var visible = true
    var decorationPreview: AvatarDecorationPreview = .stored
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let image = store.image(for: userID) {
                PhoneAvatarPlayback(image: image, reduceMotion: reduceMotion, playAnimatedImages: playAnimatedImages,
                                    active: visible && scenePhase == .active)
            } else if userID == nil, let profile {
                PhoneBrowserProfileMark(profile: profile, size: size)
            } else {
                Circle().fill(Color.accentColor.gradient)
                    .overlay { Text(initials).font(.system(size: max(10, size * 0.36), weight: .semibold, design: .rounded)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay { Circle().strokeBorder(.primary.opacity(0.09), lineWidth: 0.5) }
        .overlay {
            AvatarDecorationOverlay(id: decorationID, store: store.decorations, visible: visible)
                .frame(width: size * 1.2, height: size * 1.2).allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(displayName + " profile picture")
        .task(id: LoadIdentity(userID: userID, storageAvailable: store.storageAvailable)) {
            guard store.storageAvailable else { return }
            await store.load(for: userID, force: true)
        }
    }
    private struct LoadIdentity: Hashable { let userID: String?; let storageAvailable: Bool }
    private var decorationID: String? {
        switch decorationPreview {
        case .stored: store.decorations.selectedID(for: userID)
        case .selection(let id): id
        }
    }
    private var initials: String {
        let letters = displayName.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return letters.isEmpty ? "A" : String(letters).uppercased()
    }
}

struct PhoneAvatarPlayback: UIViewRepresentable {
    let image: ProfileAvatarImage
    let reduceMotion: Bool
    let playAnimatedImages: Bool
    let active: Bool
    func makeUIView(context: Context) -> PhoneAvatarPlaybackView { PhoneAvatarPlaybackView() }
    func updateUIView(_ view: PhoneAvatarPlaybackView, context: Context) {
        view.configure(image: image, reduceMotion: reduceMotion, playAnimatedImages: playAnimatedImages, active: active)
    }
    static func dismantleUIView(_ view: PhoneAvatarPlaybackView, coordinator: ()) { view.stop() }
}

/// A bounded local CGImage sequence, paced by the screen and paused outside visible active UI.
@MainActor final class PhoneAvatarPlaybackView: UIView {
    private var image: ProfileAvatarImage?
    private var reduceMotion = false
    private var playAnimatedImages = true
    private var active = true
    private var frameIndex = 0
    private var completedLoops = 0
    private var frameDeadline: CFTimeInterval?
    private var displayLink: CADisplayLink?
    private var scrollObservers: [NSKeyValueObservation] = []
    private var sceneObservers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.contentsGravity = .resizeAspectFill; layer.masksToBounds = true
        isUserInteractionEnabled = false
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }

    func configure(image: ProfileAvatarImage, reduceMotion: Bool, playAnimatedImages: Bool, active: Bool) {
        if self.image?.id != image.id {
            stopPlayback(); self.image = image; frameIndex = 0; completedLoops = 0
            setFrame(image.frames.first)
        }
        self.reduceMotion = reduceMotion; self.playAnimatedImages = playAnimatedImages; self.active = active
        if reduceMotion || !playAnimatedImages {
            frameIndex = 0; completedLoops = 0; setFrame(image.frames.first)
        }
        refreshPlayback()
    }
    override func layoutSubviews() { super.layoutSubviews(); refreshPlayback() }
    override func didMoveToWindow() { super.didMoveToWindow(); observeVisibility(); refreshPlayback() }
    override func didMoveToSuperview() { super.didMoveToSuperview(); observeVisibility(); refreshPlayback() }
    override var isHidden: Bool { didSet { refreshPlayback() } }

    func stop() {
        stopPlayback(); scrollObservers.removeAll()
        for observer in sceneObservers { NotificationCenter.default.removeObserver(observer) }
        sceneObservers.removeAll()
    }
    private func observeVisibility() {
        stop()
        guard window != nil else { return }
        var parent = superview
        while let view = parent {
            if let scroll = view as? UIScrollView {
                scrollObservers.append(scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.refreshPlayback() }
                })
            }
            parent = view.superview
        }
        for event in [UIApplication.didEnterBackgroundNotification, UIApplication.willResignActiveNotification,
                      UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
            sceneObservers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPlayback() }
            })
        }
    }
    private var visibleForPlayback: Bool {
        guard active, let window, !window.isHidden, window.alpha > 0.01,
              window.windowScene?.activationState == .foregroundActive, !bounds.isEmpty else { return false }
        var visibleRect = convert(bounds, to: window).intersection(window.bounds)
        var parent: UIView? = self
        while let view = parent {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view.clipsToBounds { visibleRect = visibleRect.intersection(view.convert(view.bounds, to: window)) }
            if visibleRect.isNull || visibleRect.isEmpty { return false }
            parent = view.superview
        }
        return !visibleRect.isEmpty
    }
    private func refreshPlayback() {
        guard let image, PhoneAvatarPlaybackPolicy.shouldPlay(frameCount: image.frames.count, reduceMotion: reduceMotion,
            playAnimatedImages: playAnimatedImages, visible: visibleForPlayback),
              image.loopCount == 0 || completedLoops < image.loopCount else { stopPlayback(); return }
        guard displayLink == nil else { return }
        frameDeadline = CACurrentMediaTime() + image.durations[frameIndex]
        let link = CADisplayLink(target: WeakDisplayTarget(self), selector: #selector(WeakDisplayTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20)
        displayLink = link; link.add(to: .main, forMode: .common)
    }
    fileprivate func tick(_ link: CADisplayLink) {
        guard visibleForPlayback, let image, let deadline = frameDeadline else { stopPlayback(); return }
        guard link.timestamp >= deadline else { return }
        var nextDeadline = deadline
        var advances = 0
        while link.timestamp >= nextDeadline && advances < image.frames.count {
            let next = frameIndex + 1
            if next == image.frames.count {
                completedLoops += 1
                if image.loopCount > 0 && completedLoops >= image.loopCount { stopPlayback(); return }
            }
            frameIndex = next % image.frames.count
            nextDeadline += image.durations[frameIndex]; advances += 1
        }
        setFrame(image.frames[frameIndex]); frameDeadline = nextDeadline
    }
    private func setFrame(_ frame: CGImage?) {
        CATransaction.begin(); CATransaction.setDisableActions(true); layer.contents = frame; CATransaction.commit()
    }
    private func stopPlayback() { displayLink?.invalidate(); displayLink = nil; frameDeadline = nil }
    @MainActor private final class WeakDisplayTarget: NSObject {
        weak var owner: PhoneAvatarPlaybackView?
        init(_ owner: PhoneAvatarPlaybackView) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
    }
}
