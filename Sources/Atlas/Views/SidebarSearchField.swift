import SwiftUI

struct SidebarSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AtlasMetrics.iconSize)).foregroundStyle(.secondary)
                .frame(width: 18).accessibilityHidden(true)
                .onTapGesture { focused = true }
            TextField("Search", text: $text)
                .textFieldStyle(.plain).font(.system(size: 13))
                .frame(maxWidth: .infinity).focused($focused)
                .accessibilityLabel("Search sidebar")
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if !text.isEmpty {
                ChromeButton(icon: "xmark.circle.fill", label: "Clear search") {
                    text = ""
                    focused = true
                }
            }
        }
        .padding(.leading, 9).padding(.trailing, text.isEmpty ? 9 : 1)
        .frame(height: AtlasMetrics.controlSize)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius)
                .stroke(focused ? Color.accentColor.opacity(0.4) : AtlasTheme.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}
