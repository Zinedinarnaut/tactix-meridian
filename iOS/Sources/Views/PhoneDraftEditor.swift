import SwiftUI
import UIKit

/// UIKit exposes independent spelling and correction controls that SwiftUI's
/// multiline TextField does not. The native keyboard supplies dictation.
struct PhoneDraftEditor: View {
    @Binding var text: String
    var placeholder: String
    var checkSpelling: Bool
    var automaticCorrection: Bool
    @Binding var focused: Bool
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).padding(.top, 8).allowsHitTesting(false) }
            NativePhoneDraft(text: $text, checkSpelling: checkSpelling, automaticCorrection: automaticCorrection, focused: $focused)
                .accessibilityLabel(placeholder).accessibilityIdentifier("assistant.composer")
        }
    }
}

private struct NativePhoneDraft: UIViewRepresentable {
    @Binding var text: String
    var checkSpelling: Bool
    var automaticCorrection: Bool
    @Binding var focused: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.isScrollEnabled = false
        view.autocapitalizationType = .sentences
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text && view.markedTextRange == nil {
            let selection = view.selectedRange
            view.text = text
            let length = (text as NSString).length
            let start = view.isFirstResponder ? min(selection.location, length) : length
            view.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
            view.invalidateIntrinsicContentSize()
        }
        let spelling: UITextSpellCheckingType = checkSpelling ? .yes : .no
        let correction: UITextAutocorrectionType = checkSpelling && automaticCorrection ? .yes : .no
        if view.spellCheckingType != spelling { view.spellCheckingType = spelling }
        if view.autocorrectionType != correction { view.autocorrectionType = correction }
        // Native editing owns the responder between explicit focus requests.
        // A draft/streaming/layout update must not dismiss or recreate its keyboard.
        if focused != context.coordinator.lastFocusRequest {
            context.coordinator.lastFocusRequest = focused
            if focused {
                DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
                    guard let view, view.window != nil, coordinator?.parent.focused == true else { return }
                    if !view.isFirstResponder { view.becomeFirstResponder() }
                }
            } else if view.isFirstResponder { view.resignFirstResponder() }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 280)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let maximum = UIFont.preferredFont(forTextStyle: .body).lineHeight * 5 + 16
        if uiView.isScrollEnabled != (height > maximum) { uiView.isScrollEnabled = height > maximum }
        return CGSize(width: width, height: min(maximum, max(40, height)))
    }
    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        uiView.delegate = nil
        uiView.resignFirstResponder()
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativePhoneDraft
        var lastFocusRequest = false
        init(_ parent: NativePhoneDraft) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            textView.invalidateIntrinsicContentSize()
            guard textView.markedTextRange == nil, parent.text != textView.text else { return }
            parent.text = textView.text
        }
        func textViewDidBeginEditing(_ textView: UITextView) { lastFocusRequest = true; if !parent.focused { parent.focused = true } }
        func textViewDidEndEditing(_ textView: UITextView) { lastFocusRequest = false; if parent.focused { parent.focused = false } }
    }
}
