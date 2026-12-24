import SwiftUI

/// Stable vault identifiers. Keep unknown selections intact on disk and use
/// the default face when an older client encounters a newer style.
enum DotAvatarStyle: String, CaseIterable, Identifiable {
    case clare, cloud, professor, heart, detective, frog, melody, artist, sunny
    case console, raindrop, ember, owl, explorer, sprout, stack, orbit, noir
    case custom

    var id: String { rawValue }
    var label: String {
        switch self {
        case .clare: "Starry bunny"
        case .cloud: "Cloud"
        case .professor: "Professor"
        case .heart: "Heart"
        case .detective: "Detective"
        case .frog: "Frog"
        case .melody: "Melody"
        case .artist: "Artist"
        case .sunny: "Sunny"
        case .console: "Console"
        case .raindrop: "Raindrop"
        case .ember: "Ember"
        case .owl: "Owl"
        case .explorer: "Explorer"
        case .sprout: "Sprout"
        case .stack: "Stack"
        case .orbit: "Orbit"
        case .noir: "Noir"
        case .custom: "Your image"
        }
    }

    static let plush: [Self] = [.clare, .cloud, .professor, .heart, .detective, .frog, .melody, .artist, .sunny]
    static let pixel: [Self] = [.console, .raindrop, .ember, .owl, .explorer, .sprout, .stack, .orbit, .noir]
    static let imageLimit = 1_048_576
    static let decodeLimits = ProfileAvatarLimits(maximumBytes: imageLimit, thumbnailDimension: 192)

    static func resolve(_ id: String, hasImage: Bool) -> Self {
        guard let style = Self(rawValue: id), style != .custom || hasImage else { return .clare }
        return style
    }
}

private struct DotAppearance: EnvironmentKey {
    static let defaultValue: DotStore? = nil
}

private extension EnvironmentValues {
    var appearanceStore: DotStore? {
        get { self[DotAppearance.self] }
        set { self[DotAppearance.self] = newValue }
    }
}

extension View {
    func dotAppearance(_ dot: DotStore) -> some View { environment(\.appearanceStore, dot) }
}

/// Each visible instance observes its own profile. No shared preference or
/// decoded global image cache crosses a profile switch.
@MainActor struct DotAvatar: View {
    var size: CGFloat
    var working = false
    var style: DotAvatarStyle?
    var animate = true
    @Environment(\.appearanceStore) private var dot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimated
    @Environment(\.controlActiveState) private var active
    @State private var image: ProfileAvatarImage?

    var body: some View {
        let face = style ?? DotAvatarStyle.resolve(dot?.avatarID ?? "", hasImage: dot?.avatarImage != nil)
        let motion = animate && !reduceMotion && playAnimated && active != .inactive
        Group {
            if face == .custom, let data = dot?.avatarImage {
                Group {
                    if let image, image.data == data {
                        ProfileAvatarPlayback(image: image, reduceMotion: reduceMotion, playAnimatedImages: motion)
                            .clipShape(Circle()).allowsHitTesting(false)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .task(id: data) {
                    let decoded = await Task.detached(priority: .userInitiated) {
                        try? ProfileAvatarDecoder.decode(data, limits: DotAvatarStyle.decodeLimits)
                    }.value
                    if !Task.isCancelled { image = decoded }
                }
                .onDisappear { image = nil }
            } else {
                // Tiny toolbar icons sleep unless Dot is actually working.
                let moving = motion && (working || size >= 32)
                TimelineView(.animation(minimumInterval: 1 / 24, paused: !moving)) { frame in
                    Canvas { context, bounds in
                        let time = moving ? frame.date.timeIntervalSinceReferenceDate : 0
                        let pose = DotPose(time: time, working: working && moving)
                        context.scaleBy(x: bounds.width / 104, y: bounds.height / 104)
                        if DotAvatarStyle.pixel.contains(face) {
                            DotPixelArt.draw(face, in: context, pose: pose)
                        } else {
                            DotPlushArt.draw(face, in: context, pose: pose)
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// All copies share the same clock so the profile portrait and the header
/// blink together. At time zero the whole figure rests in its neutral pose.
struct DotPose {
    let lift: CGFloat
    let yaw: CGFloat
    let tilt: CGFloat
    let eyes: CGFloat
    let beat: CGFloat
    let bounce: CGFloat

    init(time: Double, working: Bool) {
        let phase = time * (working ? 4.1 : 1.8)
        lift = sin(phase) * (working ? 2.9 : 1.1)
        yaw = sin(time * 1.27) * (working ? 3.8 : 2.1)
        tilt = sin(phase * 0.73) * (working ? 4.6 : 1.9)
        let blink = time.truncatingRemainder(dividingBy: 5.1)
        eyes = max(0.095, min(1, abs(blink - 3.1) * 10))
        beat = sin(phase * 2)
        bounce = working ? (1 - cos(phase * 1.4)) * 0.024 : 0
    }
}
enum DotStyle {
    static let canvas = Color(white: 0.052)
    static let bubble = Color(white: 0.129)
    static let card = Color(white: 0.14)
    static let field = Color(white: 0.18)
    static let muted = Color(white: 0.65)
    static let pink = Color(red: 1, green: 0.55, blue: 0.75)
}

struct DotIcon: View {
    let symbol: String
    let label: String
    var active = false
    var action: () -> Void
    @State private var hover = false

    init(_ symbol: String, _ label: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.active = active; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 29, height: 29)
                .background(.white.opacity(hover ? 0.14 : active ? 0.09 : 0.001), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label)
    }
}
