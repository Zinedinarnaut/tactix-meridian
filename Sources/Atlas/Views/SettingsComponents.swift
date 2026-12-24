import SwiftUI

struct SettingsSection<Content: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.subtitle = subtitle; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let subtitle { Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }.padding(.horizontal, 2)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

struct SettingsRow<Control: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var control: Control
    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title; self.detail = detail; self.control = control()
    }
    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            control.font(.system(size: 12)).controlSize(.small).fixedSize(horizontal: false, vertical: true)
        }.padding(14)
    }
}

struct SettingsNote: View {
    var text: String
    var icon: String?
    init(_ text: String, icon: String? = nil) { self.text = text; self.icon = icon }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let icon { Image(systemName: icon).frame(width: 15).padding(.top, 1) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 11.5)).foregroundStyle(.secondary).padding(14)
    }
}

struct SettingsActionButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? Color.white : destructive ? Color.red : Color.primary.opacity(0.85))
            .padding(.horizontal, 12).frame(height: 32)
            .background(prominent ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.1 : 0.045), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .overlay { if !prominent { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) } }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
    }
}

struct SettingsToggle: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool
    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title; self.detail = detail; _isOn = isOn
    }
    var body: some View {
        SettingsRow(title, detail: detail) {
            Toggle(title, isOn: $isOn).toggleStyle(AtlasSwitchStyle(compact: true)).accessibilityLabel(title)
        }
    }
}
