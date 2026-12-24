import SwiftUI
import UIKit

struct PhoneAddressBar<ProfileMenu: View>: View {
    @Binding var text: String
    @Binding var focused: Bool
    var isPrivate: Bool
    var isHome: Bool
    var isLoading: Bool
    var submit: (String) -> Void
    var cancel: () -> Void
    var reload: () -> Void
    var showAssistant: () -> Void
    var profileMenu: ProfileMenu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var leadingSymbol: String { isPrivate ? "eye.slash" : text.hasPrefix("https://") && !focused ? "lock" : "magnifyingglass" }

    init(text: Binding<String>, focused: Binding<Bool>, isPrivate: Bool, isHome: Bool, isLoading: Bool,
         submit: @escaping (String) -> Void, cancel: @escaping () -> Void, reload: @escaping () -> Void,
         showAssistant: @escaping () -> Void, @ViewBuilder profileMenu: () -> ProfileMenu) {
        _text = text; _focused = focused
        self.isPrivate = isPrivate; self.isHome = isHome; self.isLoading = isLoading
        self.submit = submit; self.cancel = cancel; self.reload = reload; self.showAssistant = showAssistant
        self.profileMenu = profileMenu()
    }

    var body: some View {
        HStack(spacing: 10) {
            if !focused { profileMenu.transition(.opacity) }
            HStack(spacing: 9) {
                Image(systemName: leadingSymbol)
                    .font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: leadingSymbol)
                PhoneAddressInput(text: $text, focused: $focused, submit: submit)
                    .frame(height: 42).accessibilityLabel("Address and search")
                if !focused && !isHome {
                    Button(action: reload) {
                        Image(systemName: isLoading ? "xmark" : "arrow.clockwise").font(.subheadline).frame(width: 30, height: 42)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: isLoading)
                    }.buttonStyle(PhonePressButtonStyle()).accessibilityLabel(isLoading ? "Stop loading" : "Reload page")
                        .transition(.opacity)
                }
            }.padding(.leading, 13).padding(.trailing, 4)
                .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).stroke(focused ? Color.accentColor.opacity(0.4) : PhoneTheme.line, lineWidth: 0.5).allowsHitTesting(false) }
            if focused {
                Button("Cancel", action: cancel).font(.subheadline).buttonStyle(PhonePressButtonStyle()).transition(.opacity)
            } else {
                Button(action: showAssistant) {
                    Image(systemName: "sparkles").font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background((isPrivate ? Color.primary : Color.accentColor).opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(PhonePressButtonStyle())
                    .foregroundStyle(isPrivate ? Color.secondary : Color.accentColor)
                    .disabled(isPrivate).accessibilityLabel("Ask Meridian")
                    .accessibilityHint(isPrivate ? "Unavailable in private browsing." : "Ask about the current page.")
                    .accessibilityIdentifier("browser.assistant")
                    .transition(.opacity)
            }
        }.padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial)
            .animation(reduceMotion ? nil : PhoneMotion.settle, value: focused)
    }
}

private struct PhoneAddressInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var submit: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.placeholder = "Search or enter address"
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none; field.autocorrectionType = .no; field.spellCheckingType = .no
        field.keyboardType = .webSearch; field.returnKeyType = .go; field.clearButtonMode = .whileEditing
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text && field.markedTextRange == nil { field.text = text }
        if focused && !field.isFirstResponder {
            DispatchQueue.main.async { [weak field, weak coordinator = context.coordinator] in
                guard let field, field.window != nil, coordinator?.parent.focused == true else { return }
                field.becomeFirstResponder()
            }
        } else if !focused && field.isFirstResponder { field.resignFirstResponder() }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PhoneAddressInput
        init(_ parent: PhoneAddressInput) { self.parent = parent }
        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }
        func textFieldDidBeginEditing(_ field: UITextField) {
            parent.focused = true
            DispatchQueue.main.async { [weak field] in if field?.isFirstResponder == true { field?.selectAll(nil) } }
        }
        func textFieldDidEndEditing(_ field: UITextField) { parent.focused = false }
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.submit(field.text ?? ""); field.resignFirstResponder(); return true
        }
        func textFieldShouldClear(_ textField: UITextField) -> Bool { parent.text = ""; return true }
    }
}
