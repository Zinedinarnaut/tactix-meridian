import SwiftUI

enum AtlasTheme {
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let chrome = Color(nsColor: .controlBackgroundColor)
    static let line = Color.primary.opacity(0.09)
    static let muted = Color.secondary.opacity(0.65)
}

enum AtlasMetrics {
    static let controlSize: CGFloat = 32
    static let controlHeight: CGFloat = 30
    static let iconSize: CGFloat = 14
    static let cornerRadius: CGFloat = 5
    static let panelRadius: CGFloat = 7
    static let tabRadius: CGFloat = 6
    static let tabShoulder: CGFloat = 4
    static let composerRadius: CGFloat = 14
    static let profileSize: CGFloat = 36
    static let profileIconSize: CGFloat = 27
}

enum AtlasMotion {
    static let quick = Animation.easeOut(duration: 0.18)
    static let response = Animation.spring(response: 0.32, dampingFraction: 0.88)
}

struct ChromeButton: View {
    var icon: String
    var label: String
    var active = false
    var action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: AtlasMetrics.iconSize, weight: .regular))
                .foregroundStyle(active ? Color.accentColor : .primary.opacity(isEnabled ? 0.76 : 0.28))
                .frame(width: AtlasMetrics.controlSize, height: AtlasMetrics.controlHeight)
                .background((hovered && isEnabled) || active ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
        .onHover { hovered = $0 }
    }
}

struct AssistantMark: View {
    var size: CGFloat = 40
    var body: some View {
        Image(systemName: NSImage(systemSymbolName: "apple.intelligence", accessibilityDescription: nil) == nil ? "sparkles" : "apple.intelligence")
            .font(.system(size: size * 0.73, weight: .regular))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}
