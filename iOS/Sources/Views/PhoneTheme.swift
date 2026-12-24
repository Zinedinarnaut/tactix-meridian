import SwiftUI
import UIKit

enum PhoneTheme {
    static let canvas = Color(uiColor: .systemBackground)
    static let surface = Color(uiColor: .secondarySystemBackground)
    static let grouped = Color(uiColor: .systemGroupedBackground)
    static let line = Color.primary.opacity(0.1)
}

struct PhoneChromeButton: View {
    var icon: String
    var label: String
    var active = false
    var action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 19, weight: .regular))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: icon)
                .frame(minWidth: 44, minHeight: 44)
                .background(active ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(PhonePressButtonStyle()).opacity(isEnabled ? 1 : 0.35).accessibilityLabel(label)
            .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: active)
            .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: isEnabled)
    }
}

struct PhonePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct PhoneAssistantMark: View {
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: UIImage(systemName: "apple.intelligence") == nil ? "sparkles" : "apple.intelligence")
            .font(.system(size: size)).accessibilityHidden(true)
    }
}

struct PhoneChoicePicker<Value: Hashable>: View {
    let choices: [(String, Value)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                Button { selection = choice.1 } label: {
                    Text(choice.0).font(.subheadline.weight(selection == choice.1 ? .semibold : .regular))
                        .frame(maxWidth: .infinity).frame(minHeight: 38)
                        .background { selectionBackground(for: choice.1) }
                        .contentShape(RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).accessibilityAddTraits(selection == choice.1 ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .animation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion), value: selection)
    }
    @ViewBuilder private func selectionBackground(for value: Value) -> some View {
        if selection == value {
            if reduceMotion { RoundedRectangle(cornerRadius: 9).fill(PhoneTheme.canvas).transition(.opacity) }
            else {
                RoundedRectangle(cornerRadius: 9).fill(PhoneTheme.canvas)
                    .matchedGeometryEffect(id: "selection", in: selectionNamespace)
            }
        }
    }
}
