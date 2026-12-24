import SwiftUI

/// Decoration pixels remain separate from the user's original picture and its encrypted bytes.
@MainActor struct AvatarDecorationOverlay: View {
    let id: String?
    let store: AvatarDecorationStore
    var visible = true
    @State private var still: Still?
    @State private var animated: Animated?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages
    @Environment(\.scenePhase) private var scenePhase
    private struct Still { let id: String; let image: CGImage }
    private struct Animated { let id: String; let image: ProfileAvatarImage }
    private struct WorkIdentity: Hashable { let id: String?; let animate: Bool; let store: ObjectIdentifier }
    private var canAnimate: Bool { visible && scenePhase == .active && !reduceMotion && playAnimatedImages }

    var body: some View {
        Group {
            if canAnimate, let animated, animated.id == id {
                #if os(macOS)
                ProfileAvatarPlayback(image: animated.image, reduceMotion: false, playAnimatedImages: true)
                #else
                PhoneAvatarPlayback(image: animated.image, reduceMotion: false, playAnimatedImages: true, active: true)
                #endif
            } else if let still, still.id == id {
                Image(decorative: still.image, scale: 1).resizable().scaledToFit()
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
        .task(id: WorkIdentity(id: id, animate: canAnimate, store: ObjectIdentifier(store))) {
            animated = nil
            guard let id, let entry = store.catalog.entry(for: id) else { still = nil; return }
            if let image = await store.assets.preview(for: entry), !Task.isCancelled { still = Still(id: id, image: image) }
            guard canAnimate, !Task.isCancelled, entry.animated else { return }
            do {
                let image = try await store.assets.animation(for: entry)
                guard !Task.isCancelled else { return }
                animated = Animated(id: id, image: image)
            } catch { /* A bounded bundled still remains visible when offline or animation is unavailable. */ }
        }
    }
}
