import UIKit

/// A local visual surface for the native refresh control. It never owns the gesture or reload.
@MainActor final class PhoneRefreshIndicatorView: UIView {
    private enum Phase: Equatable { case idle, pulling, loading, settling }
    private var phase = Phase.idle
    private var progress: CGFloat = 0
    private var active = false
    private var hapticSent = false
    private var hapticPrepared = false
    private var reduceMotion = UIAccessibility.isReduceMotionEnabled
    private let reduceMotionProvider: @MainActor () -> Bool
    private var accessibilityObserver: NSObjectProtocol?
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let arrow = CAShapeLayer()
    private let artwork = CALayer()
    private let haptic = UISelectionFeedbackGenerator()
    private static let rotationKey = "Atlas.refresh.rotation"

    init(reduceMotionProvider: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.reduceMotionProvider = reduceMotionProvider
        super.init(frame: .zero)
        isUserInteractionEnabled = false; isAccessibilityElement = false
        layer.addSublayer(artwork)
        for shape in [track, ring, arrow] {
            shape.fillColor = UIColor.clear.cgColor; shape.lineCap = .round; shape.lineJoin = .round
            shape.lineWidth = 2; artwork.addSublayer(shape)
        }
        track.strokeColor = UIColor.systemTeal.withAlphaComponent(0.16).cgColor
        artwork.opacity = 0
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PhoneRefreshIndicatorView, _) in view.updateColors() }
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let size: CGFloat = 26
        artwork.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        artwork.position = CGPoint(x: bounds.midX, y: bounds.midY)
        for shape in [track, ring, arrow] { shape.frame = artwork.bounds }
        let center = CGPoint(x: size / 2, y: size / 2), radius: CGFloat = 9.5
        let path = UIBezierPath(arcCenter: center, radius: radius, startAngle: -.pi / 2,
                                endAngle: .pi * 1.5, clockwise: true).cgPath
        track.path = path; ring.path = path
        CATransaction.commit()
        applyPullArtwork()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { setActive(false) }
    }
    override func tintColorDidChange() { super.tintColorDidChange(); updateColors() }

    func setActive(_ value: Bool) {
        active = value
        if value {
            if accessibilityObserver == nil {
                accessibilityObserver = NotificationCenter.default.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
                    object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshAccessibility() } }
            }
            refreshAccessibility()
        } else {
            if let accessibilityObserver { NotificationCenter.default.removeObserver(accessibilityObserver); self.accessibilityObserver = nil }
            phase = .idle; progress = 0; hapticSent = false; hapticPrepared = false
            artwork.removeAllAnimations(); ring.removeAllAnimations(); arrow.removeAllAnimations()
            CATransaction.begin(); CATransaction.setDisableActions(true); artwork.opacity = 0; artwork.transform = CATransform3DIdentity; CATransaction.commit()
        }
    }
    func invalidate() { setActive(false) }

    func beginPull() {
        guard active, phase != .loading else { return }
        phase = .pulling; progress = 0; hapticSent = false; hapticPrepared = false
        artwork.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true); artwork.transform = CATransform3DIdentity; CATransaction.commit()
    }
    func updatePull(distance: CGFloat, threshold: CGFloat, isDragging: Bool) {
        guard active, phase != .loading, phase != .idle || isDragging else { return }
        let amount = min(1, max(0, distance / max(1, threshold)))
        guard amount > 0 || progress > 0 || phase == .settling else { return }
        progress = amount
        if isDragging {
            phase = .pulling
            if amount >= 0.6 && !hapticPrepared { hapticPrepared = true; haptic.prepare() }
            if amount >= 1 { sendHapticOnce() }
        }
        applyPullArtwork()
        if amount == 0 && !isDragging { phase = .idle }
    }
    func beginLoading() {
        guard active else { return }
        if phase != .loading { sendHapticOnce() }
        phase = .loading; progress = 1
        artwork.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        artwork.opacity = 1; artwork.transform = CATransform3DIdentity
        ring.strokeStart = 0; ring.strokeEnd = reduceMotion ? 0.88 : 0.72
        arrow.opacity = 0; track.opacity = 1
        CATransaction.commit()
        updateLoadingAnimation()
    }
    func finish() {
        guard phase != .idle else { return }
        phase = .settling; progress = 0
        let presentation = artwork.presentation()
        let currentOpacity = presentation?.opacity ?? artwork.opacity
        let currentTransform = presentation?.transform ?? artwork.transform
        artwork.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        artwork.opacity = 0; artwork.transform = currentTransform
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = currentOpacity; fade.toValue = 0; fade.duration = reduceMotion ? 0.14 : 0.22
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        artwork.add(fade, forKey: "Atlas.refresh.finish")
        // UIKit owns the surrounding inset settlement; this view does not move the webpage.
        phase = .idle; hapticSent = false
    }
    func refreshAccessibility() {
        let value = reduceMotionProvider()
        guard reduceMotion != value else { return }
        reduceMotion = value
        if phase == .loading { beginLoading() }
        else { applyPullArtwork() }
    }

    private func sendHapticOnce() {
        guard !hapticSent else { return }
        hapticSent = true; haptic.selectionChanged()
    }
    private func updateColors() {
        // The control may inherit a transparent tint to suppress its stock spinner.
        let accent = UIColor.systemBlue.resolvedColor(with: traitCollection)
        ring.strokeColor = accent.cgColor
        arrow.strokeColor = UIColor.systemTeal.resolvedColor(with: traitCollection).cgColor
        track.strokeColor = UIColor.systemTeal.resolvedColor(with: traitCollection).withAlphaComponent(0.16).cgColor
    }
    private func applyPullArtwork() {
        guard phase != .loading else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.strokeStart = 0; ring.strokeEnd = reduceMotion ? 0.88 : 0.06 + progress * 0.84
        let visibility = min(1, progress / 0.30)
        artwork.opacity = Float(visibility); arrow.opacity = reduceMotion ? 0 : Float(visibility)
        track.opacity = Float(0.35 + progress * 0.65)
        let angle = -.pi / 2 + (0.06 + progress * 0.84) * .pi * 2
        let center = CGPoint(x: 13, y: 13), radius: CGFloat = 9.5
        let tip = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        let tangent = CGPoint(x: -sin(angle), y: cos(angle))
        let radial = CGPoint(x: cos(angle), y: sin(angle))
        let length: CGFloat = 3.5
        let path = UIBezierPath()
        path.move(to: CGPoint(x: tip.x - tangent.x * length + radial.x * length * 0.72,
                             y: tip.y - tangent.y * length + radial.y * length * 0.72))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x - tangent.x * length - radial.x * length * 0.72,
                                y: tip.y - tangent.y * length - radial.y * length * 0.72))
        arrow.path = path.cgPath
        CATransaction.commit()
    }
    private func updateLoadingAnimation() {
        artwork.removeAnimation(forKey: Self.rotationKey)
        guard active, phase == .loading, !reduceMotion else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0; spin.toValue = CGFloat.pi * 2; spin.duration = 0.90
        spin.repeatCount = .infinity; spin.timingFunction = CAMediaTimingFunction(name: .linear)
        artwork.add(spin, forKey: Self.rotationKey)
    }
}
