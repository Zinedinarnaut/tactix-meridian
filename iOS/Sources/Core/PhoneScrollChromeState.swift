import Foundation

/// Ephemeral direction hysteresis. Only committed visibility changes reach SwiftUI.
struct PhoneScrollChromeState {
    struct Sample {
        var offsetY: CGFloat
        var contentHeight: CGFloat
        var viewportHeight: CGFloat
        var topInset: CGFloat = 0
        var bottomInset: CGFloat = 0
        var isUserScrolling = true
        var isRefreshing = false
        var isZooming = false

        var position: CGFloat { offsetY + topInset }
        var range: CGFloat { max(0, contentHeight + topInset + bottomInset - viewportHeight) }
        var isValid: Bool {
            [offsetY, contentHeight, viewportHeight, topInset, bottomInset].allSatisfy(\.isFinite) && viewportHeight > 0
        }
        func hasSameGeometry(as other: Sample) -> Bool {
            abs(contentHeight - other.contentHeight) < 1 && abs(viewportHeight - other.viewportHeight) < 1 &&
                abs(topInset - other.topInset) < 1 && abs(bottomInset - other.bottomInset) < 1
        }
    }

    private(set) var isHidden = false
    private var previous: Sample?
    private var travel: CGFloat = 0

    mutating func reset() { isHidden = false; beginGesture() }
    mutating func beginGesture() { previous = nil; travel = 0 }

    mutating func update(_ sample: Sample) -> Bool? {
        guard sample.isValid else { beginGesture(); return reveal() }
        if sample.isRefreshing || sample.isZooming || sample.range <= 80 || sample.position <= 12 {
            previous = sample; travel = 0
            return reveal()
        }
        // Rubber-band return and viewport/inset changes are not a reversal of user intent.
        guard sample.position <= sample.range else { beginGesture(); return nil }
        let old = previous
        previous = sample
        guard sample.isUserScrolling, let old, old.hasSameGeometry(as: sample) else { travel = 0; return nil }
        let delta = sample.position - old.position
        guard abs(delta) > 0.1 else { return nil }
        travel = delta > 0 ? max(0, travel) + delta : min(0, travel) + delta
        if !isHidden && sample.position > 72 && travel >= 48 {
            isHidden = true; travel = 0; return true
        }
        if isHidden && travel <= -16 { return reveal() }
        return nil
    }

    private mutating func reveal() -> Bool? {
        travel = 0
        guard isHidden else { return nil }
        isHidden = false
        return false
    }
}
