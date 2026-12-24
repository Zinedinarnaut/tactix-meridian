import AppKit
import SwiftUI

/// A narrow native text-system bridge: SwiftUI owns the draft and focus request;
/// AppKit owns selection, marked text, spelling indicators and the undo stack.
@MainActor
struct SpellingDraftEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var checkSpelling: Bool
    var automaticCorrection: Bool
    var fontSize: CGFloat
    var minLines: Int
    var maxLines: Int
    @Binding var focused: Bool
    var onSubmit: () -> Void
    var onPasteImage: ((Data) -> Void)?

    init(text: Binding<String>, placeholder: String = "", checkSpelling: Bool = true,
         automaticCorrection: Bool = true, fontSize: CGFloat = 16, minLines: Int = 1,
         maxLines: Int = 6, focused: Binding<Bool> = .constant(false), onPasteImage: ((Data) -> Void)? = nil,
         onSubmit: @escaping () -> Void = {}) {
        _text = text; self.placeholder = placeholder; self.checkSpelling = checkSpelling
        self.automaticCorrection = automaticCorrection; self.fontSize = fontSize
        self.minLines = max(1, minLines); self.maxLines = max(max(1, minLines), maxLines)
        _focused = focused; self.onSubmit = onSubmit; self.onPasteImage = onPasteImage
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> SpellingEditorScrollView {
        let view = SpellingEditorScrollView()
        view.editor.delegate = context.coordinator
        view.editor.onPasteImage = onPasteImage
        view.editor.string = text
        configure(view)
        return view
    }
    func updateNSView(_ view: SpellingEditorScrollView, context: Context) {
        let previous = context.coordinator.parent
        context.coordinator.parent = self
        view.editor.onPasteImage = onPasteImage
        let metricsChanged = previous.fontSize != fontSize || previous.minLines != minLines || previous.maxLines != maxLines
        if metricsChanged || previous.placeholder != placeholder || previous.checkSpelling != checkSpelling ||
            previous.automaticCorrection != automaticCorrection {
            configure(view)
            if metricsChanged { view.invalidateIntrinsicContentSize() }
        }
        if view.editor.string != text, !view.editor.hasMarkedText() {
            context.coordinator.updating = true
            if view.editor.applyExternalText(text) { view.invalidateIntrinsicContentSize() }
            context.coordinator.updating = false
        }
        // Focus changes are requests, not a reason to steal first responder on
        // every spelling, sizing or binding update.
        if focused != context.coordinator.lastFocusRequest {
            context.coordinator.lastFocusRequest = focused
            view.requestFocus(focused)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpellingEditorScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(100, nsView.bounds.width)
        return CGSize(width: width, height: nsView.height(for: width))
    }
    static func dismantleNSView(_ view: SpellingEditorScrollView, coordinator: Coordinator) { view.editor.delegate = nil; view.editor.onPasteImage = nil }

    private func configure(_ view: SpellingEditorScrollView) {
        view.minLines = minLines; view.maxLines = maxLines
        view.editor.placeholder = placeholder
        let font = NSFont.systemFont(ofSize: fontSize)
        if view.editor.font != font { view.editor.font = font }
        view.editor.setAccessibilityLabel(placeholder.isEmpty ? "Draft" : placeholder)
        view.editor.isContinuousSpellCheckingEnabled = checkSpelling
        view.editor.wantsAutomaticCorrection = checkSpelling && automaticCorrection
        view.editor.updateCorrectionProtection()
        view.configureWrapping()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SpellingDraftEditor
        var updating = false
        var lastFocusRequest = false
        init(parent: SpellingDraftEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? SpellingTextView else { return }
            view.updateCorrectionProtection()
            view.needsDisplay = true
            view.enclosingScrollView?.invalidateIntrinsicContentSize()
            guard !updating, !view.hasMarkedText(), parent.text != view.string else { return }
            parent.text = view.string
        }
        func focusChanged(_ focused: Bool) {
            // A newer SwiftUI request wins over a queued AppKit notification.
            guard parent.focused == lastFocusRequest, parent.focused != focused else { return }
            lastFocusRequest = focused
            parent.focused = focused
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? SpellingTextView)?.updateCorrectionProtection()
        }
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            if parent.maxLines > 1 && (modifiers.contains(.shift) || modifiers.contains(.option)) { return false }
            parent.onSubmit()
            return true
        }
    }
}

@MainActor
final class SpellingEditorScrollView: NSScrollView {
    let editor: SpellingTextView
    var minLines = 1
    var maxLines = 6
    private var focusWhenAttached = false

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        editor = SpellingTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        drawsBackground = false; borderType = .noBorder
        hasVerticalScroller = false; hasHorizontalScroller = false
        automaticallyAdjustsContentInsets = false
        contentInsets = .init()
        documentView = editor
        editor.isRichText = false; editor.importsGraphics = false
        editor.isEditable = true; editor.isSelectable = true; editor.allowsUndo = true
        editor.drawsBackground = false; editor.textColor = .labelColor
        editor.textContainerInset = .zero
        editor.minSize = .zero; editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(for: max(100, bounds.width))) }
    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = contentSize.width
        super.setFrameSize(newSize)
        if oldWidth != contentSize.width { configureWrapping() }
    }
    func configureWrapping() {
        guard let container = editor.textContainer else { return }
        let width = max(1, contentSize.width)
        editor.isHorizontallyResizable = maxLines == 1
        editor.autoresizingMask = maxLines == 1 ? [] : [.width]
        container.widthTracksTextView = maxLines != 1
        container.containerSize = NSSize(width: maxLines == 1 ? 1_000_000 : width, height: CGFloat.greatestFiniteMagnitude)
        editor.layoutManager?.ensureLayout(for: container)
        let used = editor.layoutManager?.usedRect(for: container) ?? .zero
        let line = editor.layoutManager?.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: 16)) ?? 20
        editor.setFrameSize(NSSize(width: maxLines == 1 ? max(width, used.width + 1) : width, height: max(line, used.height)))
    }
    func height(for width: CGFloat) -> CGFloat {
        guard let container = editor.textContainer, let layout = editor.layoutManager else { return 22 }
        let font = editor.font ?? .systemFont(ofSize: 16)
        let line = layout.defaultLineHeight(for: font)
        let minimum = line * CGFloat(minLines)
        let maximum = line * CGFloat(maxLines)
        if minLines == maxLines || editor.string.isEmpty { return ceil(minimum) }
        // SwiftUI asks about several hypothetical widths in a single layout.
        // Changing the live TextKit container here causes another sizing pass.
        let target = max(1, width)
        let height: CGFloat
        if abs(container.containerSize.width - target) < 0.5 {
            layout.ensureLayout(for: container)
            height = layout.usedRect(for: container).height
        } else {
            height = (editor.string as NSString).boundingRect(
                with: CGSize(width: target, height: maximum), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]).height
        }
        return ceil(max(minimum, min(maximum, height)))
    }
    func requestFocus(_ focused: Bool) {
        focusWhenAttached = focused && window == nil
        guard let window, (window.firstResponder === editor) != focused else { return }
        window.makeFirstResponder(focused ? editor : nil)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if focusWhenAttached, let window { focusWhenAttached = false; window.makeFirstResponder(editor) }
    }
}

@MainActor
final class SpellingTextView: NSTextView {
    var onPasteImage: ((Data) -> Void)?
    override func paste(_ sender: Any?) {
        if let onPasteImage, let type = NSPasteboard.general.availableType(from: [.png, .tiff]),
           let image = NSPasteboard.general.data(forType: type) {
            onPasteImage(image)
            return
        }
        super.paste(sender)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), onPasteImage != nil,
           NSPasteboard.general.availableType(from: [.png, .tiff]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    var placeholder = "" { didSet { needsDisplay = true } }
    var wantsAutomaticCorrection = true
    private var protectedText = ""
    private var protectedRanges: [NSRange] = []

    // Clicking an empty editor can focus it without starting an edit. Conversely,
    // replacing draft text programmatically need not move the insertion point here.
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        reportFocusAfterTransition()
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        reportFocusAfterTransition()
        return true
    }
    private func reportFocusAfterTransition() {
        // NSWindow finishes installing the responder after these hooks return.
        // Read the final owner so rapid handoffs cannot replay stale focus.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window,
                  let coordinator = self.delegate as? SpellingDraftEditor.Coordinator else { return }
            coordinator.focusChanged(window.firstResponder === self)
        }
    }

    private func protection() -> [NSRange] {
        if protectedText != string {
            protectedText = string
            protectedRanges = string.utf16.count <= 32_768 ? SpellingProtection.ranges(in: string) : []
        }
        return protectedRanges
    }
    func updateCorrectionProtection() {
        let caret = selectedRange().location
        let protected = protection().contains { caret >= $0.location && caret <= NSMaxRange($0) }
        let enabled = wantsAutomaticCorrection && !hasMarkedText() && string.utf16.count <= 32_768 && !protected
        if isAutomaticSpellingCorrectionEnabled != enabled { isAutomaticSpellingCorrectionEnabled = enabled }
    }

    func filteredCheckingResults(_ results: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        let protected = protection()
        let provider = NativeSpellingProvider()
        return results.filter { result in
            guard SpellingProtection.valid(result.range, length: (string as NSString).length) else { return false }
            if protected.contains(where: { NSIntersectionRange($0, result.range).length > 0 }) { return false }
            let replacement = result.resultType.contains(.correction) || result.resultType.contains(.replacement)
            guard replacement else { return true }
            guard wantsAutomaticCorrection, string.utf16.count <= 32_768, !hasMarkedText(),
                  SpellingProtection.eligible(result.range, in: string, protected: protected),
                  let proposed = result.replacementString, SpellingProtection.plainLowercaseWord(proposed),
                  SpellingProtection.similar((string as NSString).substring(with: result.range), proposed) else { return false }
            let paragraphRange = (string as NSString).paragraphRange(for: result.range)
            let paragraph = (string as NSString).substring(with: paragraphRange)
            guard provider.canCheck(SpellingProtection.prose(in: paragraph, excluding: SpellingProtection.ranges(in: paragraph)), language: provider.preferredLanguage) else { return false }
            let checker = NSSpellChecker.shared
            if let correction = checker.correction(forWordRange: result.range, in: string, language: provider.preferredLanguage, inSpellDocumentWithTag: spellCheckerDocumentTag) {
                return correction == proposed
            }
            let guesses = Set(checker.guesses(forWordRange: result.range, in: string, language: provider.preferredLanguage, inSpellDocumentWithTag: spellCheckerDocumentTag) ?? [])
            return guesses.count == 1 && guesses.contains(proposed)
        }
    }
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange,
        types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any], orthography: NSOrthography, wordCount: Int) {
        super.handleTextCheckingResults(filteredCheckingResults(results), forRange: range, types: checkingTypes,
                                       options: options, orthography: orthography, wordCount: wordCount)
    }

    /// Native insertion preserves AppKit undo behavior and maps the existing
    /// selection through the smallest whole-grapheme change. IME text wins until
    /// composition is committed; a SwiftUI refresh never replaces marked text.
    @discardableResult func applyExternalText(_ text: String) -> Bool {
        guard text != string, !hasMarkedText() else { return false }
        let before = string
        var a = before.startIndex, b = text.startIndex
        while a < before.endIndex, b < text.endIndex, before[a] == text[b] { a = before.index(after: a); b = text.index(after: b) }
        var x = before.endIndex, y = text.endIndex
        while x > a, y > b {
            let previousX = before.index(before: x), previousY = text.index(before: y)
            guard before[previousX] == text[previousY] else { break }
            x = previousX; y = previousY
        }
        let range = NSRange(a..<x, in: before)
        let replacement = String(text[b..<y])
        let edit = SpellingEdit(range: range, original: String(before[a..<x]), replacement: replacement)
        let selected = selectedRanges.map {
            before.isEmpty && $0.rangeValue.length == 0 ? NSRange(location: text.utf16.count, length: 0)
                : SpellingSelection.map($0.rangeValue, through: [edit])
        }
        insertText(replacement, replacementRange: range)
        let length = (string as NSString).length
        selectedRanges = selected.map { NSValue(range: NSRange(location: min($0.location, length), length: min($0.length, max(0, length - $0.location)))) }
        updateCorrectionProtection(); needsDisplay = true
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholder.isEmpty {
            (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.placeholderTextColor])
        }
    }
}
