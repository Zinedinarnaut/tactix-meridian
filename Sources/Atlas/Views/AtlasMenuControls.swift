import SwiftUI

/// Shared menu targets for the new tab, Dot and Settings. Keep keyboard and
/// VoiceOver activation while drawing the row with Atlas spacing and states.
struct AtlasMenuRow: View {
    let icon: String
    let title: String
    var checked = false
    var disclosure: String?
    var toggle: Bool?
    var destructive = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(destructive ? Color.red : .primary.opacity(0.76)).frame(width: 19)
                Text(verbatim: title).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(destructive ? Color.red : .primary).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if let toggle {
                    AtlasSwitchMark(isOn: toggle)
                } else if checked {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.accentColor)
                } else if let disclosure {
                    Image(systemName: disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 35)
            .background(Color.primary.opacity(enabled && hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel(title).accessibilityValue(toggle.map { $0 ? "On" : "Off" } ?? "")
            .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

struct AtlasSegments: View {
    let items: [String]
    @Binding var selected: String
    @State private var hovering: String?
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 3) {
            ForEach(items, id: \.self) { label in
                let current = selected == label
                Button {
                    if !current { selected = label }
                } label: {
                    Text(verbatim: label).font(.system(size: 12, weight: current ? .semibold : .medium))
                        .foregroundStyle(Color.primary.opacity(current ? 1 : 0.72))
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
                        .background(current ? Color.accentColor.opacity(0.19) : Color.primary.opacity(hovering == label ? 0.06 : 0),
                                    in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                        .overlay { if current { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(Color.accentColor.opacity(0.36)) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(current ? .isSelected : [])
                    .onHover { if $0 { hovering = label } else if hovering == label { hovering = nil } }
            }
        }.padding(4).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))
            .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius).stroke(AtlasTheme.line).allowsHitTesting(false) }
            .opacity(enabled ? 1 : 0.5)
    }
}

/// Modal decisions keep their original review step and Escape behavior.
/// Return never approves sharing data or deleting it.
struct AtlasConfirmation: View {
    let title: String
    let detail: String
    let actionTitle: String
    var destructive = false
    var cancelable = true
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(verbatim: title).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: detail).font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Spacer()
                if cancelable {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        .buttonStyle(SettingsActionButtonStyle())
                }
                Button(actionTitle) {
                    dismiss()
                    confirm()
                }.buttonStyle(SettingsActionButtonStyle(prominent: !destructive, destructive: destructive))
            }.padding(.top, 6)
        }.padding(22).frame(width: 398).background(AtlasTheme.canvas)
    }
}

private struct AtlasSwitchMark: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Capsule().fill(isOn ? Color.accentColor : .secondary.opacity(0.32))
            .frame(width: 30, height: 18)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.13), radius: 1, y: 1)
            }
            .animation(reduceMotion ? nil : AtlasMotion.quick, value: isOn)
    }
}

struct AtlasSwitchStyle: ToggleStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                if !compact { configuration.label }
                AtlasSwitchMark(isOn: configuration.isOn)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}
