import SwiftUI

struct SettingsChoice<Value: Hashable>: Identifiable {
    var title: String
    var value: Value
    var icon: String?
    var disabled: Bool
    var id: Value { value }
    init(_ title: String, value: Value, icon: String? = nil, disabled: Bool = false) {
        self.title = title; self.value = value; self.icon = icon; self.disabled = disabled
    }
}

struct SettingsChoicePicker<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var choices: [SettingsChoice<Value>]
    @State private var presented = false
    @FocusState private var focused: Value?
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    private var selected: SettingsChoice<Value>? { choices.first { $0.value == selection } }

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 8) {
                Text(selected?.title ?? "Choose…").lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }.font(.system(size: 12)).foregroundStyle(Color.primary.opacity(isEnabled ? 0.85 : 0.4))
                .padding(.horizontal, 11).frame(width: 200, height: 32)
                .background(Color.primary.opacity(hovered && isEnabled ? 0.065 : 0.035), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) }
                .contentShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
        }.buttonStyle(.plain).fixedSize()
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }
                }.frame(width: 246).frame(maxHeight: 360)
            }
            .onHover { hovered = $0 }.help("Choose \(title.lowercased())")
            .accessibilityLabel(title).accessibilityValue(selected?.title ?? "Choose")
    }

    private var rows: some View {
        VStack(spacing: 1) {
            ForEach(choices) { choice in
                AtlasMenuRow(icon: choice.icon ?? (choice.value == selection ? "circle.inset.filled" : "circle"),
                             title: choice.title, checked: choice.value == selection) {
                    presented = false
                    if selection != choice.value { selection = choice.value }
                }.disabled(choice.disabled).focused($focused, equals: choice.value)
            }
        }.padding(8).fixedSize(horizontal: false, vertical: true)
            .onAppear { focused = choices.first { $0.value == selection && !$0.disabled }?.value ?? choices.first { !$0.disabled }?.value }
            .onExitCommand { presented = false }
            .onMoveCommand { direction in
                guard direction == .up || direction == .down else { return }
                let values = choices.filter { !$0.disabled }.map(\.value)
                guard !values.isEmpty else { return }
                let current = values.firstIndex { $0 == focused } ?? 0
                focused = values[(current + (direction == .up ? -1 : 1) + values.count) % values.count]
            }
    }
}
