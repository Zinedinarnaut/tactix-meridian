import AppKit
import CryptoKit
import SwiftUI

@MainActor struct ProfileAvatar: View {
    let userID: String?
    let size: CGFloat
    var displayName = "Personal"
    var store: ProfileAvatarStore = .shared
    var visible = true
    var decorationPreview: AvatarDecorationPreview = .stored
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let image = store.image(for: userID) {
                ProfileAvatarPlayback(image: image, reduceMotion: reduceMotion, playAnimatedImages: playAnimatedImages && visible && scenePhase == .active)
            } else {
                ZStack {
                    Circle().fill(fallbackColor.gradient)
                    Text(initials).font(.system(size: max(9, size * 0.36), weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: max(1, size), height: max(1, size)).clipShape(Circle())
        .overlay { Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .overlay {
            AvatarDecorationOverlay(id: decorationID, store: store.decorations, visible: visible)
                .frame(width: max(1, size) * 1.2, height: max(1, size) * 1.2).allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(displayName) profile picture")
        .task(id: LoadIdentity(userID: userID, ready: store.decorations.storageAvailable)) {
            guard store.decorations.storageAvailable else { return }
            await store.load(for: userID)
        }
    }

    private struct LoadIdentity: Hashable { let userID: String?; let ready: Bool }
    private var decorationID: String? {
        switch decorationPreview {
        case .stored: store.decorations.selectedID(for: userID)
        case .selection(let id): id
        }
    }
    private var initials: String {
        let words = displayName.split(whereSeparator: { $0.isWhitespace })
        let letters = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "P" : String(letters).uppercased()
    }
    private var fallbackColor: Color {
        let colors: [Color] = [.indigo, .teal, .blue, .purple, .brown, .pink]
        let digest = SHA256.hash(data: Data(ProfileAvatarStore.scope(for: userID).utf8))
        return colors[Int(Array(digest).first ?? 0) % colors.count]
    }
}

/// AppKit supplies window occlusion and scroll visibility that a SwiftUI onAppear
/// alone cannot detect. Playback never writes artwork to disk.
@MainActor struct ProfileAvatarPlayback: NSViewRepresentable {
    let image: ProfileAvatarImage
    let reduceMotion: Bool
    let playAnimatedImages: Bool
    func makeNSView(context: Context) -> ProfileAvatarPlaybackView { ProfileAvatarPlaybackView() }
    func updateNSView(_ view: ProfileAvatarPlaybackView, context: Context) {
        view.configure(image: image, reduceMotion: reduceMotion, playAnimatedImages: playAnimatedImages)
    }
    static func dismantleNSView(_ view: ProfileAvatarPlaybackView, coordinator: ()) { view.stop() }
}
