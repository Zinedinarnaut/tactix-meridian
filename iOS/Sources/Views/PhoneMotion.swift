import SwiftUI

/// Shared timings for app chrome. Web content and privacy boundaries keep their own lifecycle.
enum PhoneMotion {
    static let quick = Animation.easeOut(duration: 0.18)
    static let response = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let settle = Animation.spring(response: 0.42, dampingFraction: 0.90)
    static let reduced = Animation.easeOut(duration: 0.12)

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }
}
