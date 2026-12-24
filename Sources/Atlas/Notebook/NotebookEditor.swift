import AppKit
import SwiftUI

@MainActor enum NotebookTypography {
    static let lineHeight: CGFloat = 29
    static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        return style
    }()
    static let yellow = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.52, green: 0.4, blue: 0.05, alpha: 0.96)
            : NSColor(srgbRed: 1, green: 0.87, blue: 0.28, alpha: 0.65)
    }

    static func attributes(_ styles: Set<NotebookStyle>) -> [NSAttributedString.Key: Any] {
        var traits: NSFontTraitMask = []
        if styles.contains(.bold) { traits.insert(.boldFontMask) }
        if styles.contains(.italic) { traits.insert(.italicFontMask) }
        let font = NSFontManager.shared.font(withFamily: "Georgia", traits: traits,
            weight: styles.contains(.bold) ? 9 : 5, size: 17) ?? NSFont.systemFont(ofSize: 17)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor,
                                                    .paragraphStyle: paragraph]
        if styles.contains(.underline) { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if styles.contains(.highlight) { attrs[.backgroundColor] = yellow }
        return attrs
    }

    static func styles(_ attributes: [NSAttributedString.Key: Any]) -> Set<NotebookStyle> {
        var result: Set<NotebookStyle> = []
        if let font = attributes[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.boldFontMask) { result.insert(.bold) }
            if traits.contains(.italicFontMask) { result.insert(.italic) }
        }
        if let line = attributes[.underlineStyle] as? Int, line != 0 { result.insert(.underline) }
        if attributes[.backgroundColor] != nil { result.insert(.highlight) }
        return result
    }

    static func render(_ body: NotebookText) -> NSAttributedString {
        let output = NSMutableAttributedString(string: body.text, attributes: attributes([]))
        if body.valid {
            for run in body.runs { output.setAttributes(attributes(run.styles), range: run.range) }
        }
        return output
    }

    static func read(_ text: NSAttributedString) -> NotebookText {
        var value = NotebookText(text: text.string)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
            let style = styles(attrs)
            guard !style.isEmpty else { return }
            if let last = value.runs.last, NSMaxRange(last.range) == range.location, last.styles == style {
                value.runs[value.runs.count - 1].range.length += range.length
            } else {
                value.runs.append(.init(range: range, styles: style))
            }
        }
        return value
    }
}

@MainActor final class NotebookFormatController {
    weak var editor: NotebookTextView?
    func toggle(_ style: NotebookStyle) { editor?.toggle(style) }
    func focus() {
        if let editor { editor.window?.makeFirstResponder(editor) }
    }
}

/// The style toolbar uses the same text ranges and undo manager as typing.
@MainActor final class NotebookTextView: NSTextView {
    override func draw(_ dirtyRect: NSRect) {
        let rules = NSBezierPath()
        rules.lineWidth = 0.65
        let step = NotebookTypography.lineHeight
        let offset = textContainerInset.height + step - 2
        let first = max(0, floor((dirtyRect.minY - offset) / step))
        for y in stride(from: first * step + offset, through: dirtyRect.maxY, by: step) {
            rules.move(to: .init(x: dirtyRect.minX, y: y))
            rules.line(to: .init(x: dirtyRect.maxX, y: y))
        }
        NSColor.systemBlue.withAlphaComponent(0.22).setStroke()
        rules.stroke()
        super.draw(dirtyRect)
        if string.isEmpty, window?.firstResponder !== self {
            let label = "Start writing…" as NSString
            label.draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height + 6),
                       withAttributes: [.font: NSFont(name: "Georgia-Italic", size: 16) ?? NSFont.systemFont(ofSize: 16),
                                        .foregroundColor: NSColor.placeholderTextColor])
        }
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let shortcuts: [String: NotebookStyle] = ["b": .bold, "i": .italic, "u": .underline]
            if let style = shortcuts[event.charactersIgnoringModifiers?.lowercased() ?? ""] {
                toggle(style)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func toggle(_ command: NotebookStyle) {
        guard let storage = textStorage else { return }
        window?.makeFirstResponder(self)
        let range = selectedRange()
        guard range.location <= storage.length, range.length <= storage.length - range.location else { return }
        if range.length == 0 {
            var styles = NotebookTypography.styles(typingAttributes)
            styles.formSymmetricDifference([command])
            typingAttributes = NotebookTypography.attributes(styles)
            return
        }

        let source = storage.attributedSubstring(from: range)
        let replacement = NSMutableAttributedString(attributedString: source)
        let remove = NotebookTypography.styles(source.attributes(at: 0, effectiveRange: nil)).contains(command)
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, span, _ in
            var styles = NotebookTypography.styles(attrs)
            if remove { styles.remove(command) } else { styles.insert(command) }
            replacement.setAttributes(NotebookTypography.attributes(styles), range: span)
        }
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setSelectedRange(range)
    }
}

@MainActor private final class NotebookScrollView: NSScrollView {
    let editor: NotebookTextView
    init() {
        let layout = NSLayoutManager()
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 460, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        editor = NotebookTextView(frame: CGRect(x: 0, y: 0, width: 460, height: 360), textContainer: container)
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        hasHorizontalScroller = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsImageEditing = false
        editor.drawsBackground = false
        editor.isEditable = true
        editor.isSelectable = true
        editor.allowsUndo = true
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = true
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = .init(width: 12, height: 6)
        editor.textContainer?.widthTracksTextView = true
        editor.defaultParagraphStyle = NotebookTypography.paragraph
        editor.typingAttributes = NotebookTypography.attributes([])
        editor.setAccessibilityLabel("Notebook page")
        documentView = editor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = max(1, contentSize.width)
        let height = max(1, contentSize.height)
        editor.minSize = NSSize(width: 0, height: height)
        if abs(editor.frame.width - width) > 0.5 || editor.frame.height < height {
            editor.setFrameSize(.init(width: width, height: max(height, editor.frame.height)))
            editor.sizeToFit()
        }
    }
}

@MainActor struct NotebookEditor: NSViewRepresentable {
    let value: NotebookText
    let controller: NotebookFormatController
    let onEdit: (NotebookText) -> Void

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var last: NotebookText?
        var programmatic = false
        var onEdit: (NotebookText) -> Void
        init(onEdit: @escaping (NotebookText) -> Void) { self.onEdit = onEdit }

        func textDidChange(_ notification: Notification) {
            guard !programmatic, let field = notification.object as? NSTextView,
                  !field.hasMarkedText(), let storage = field.textStorage else { return }
            let value = NotebookTypography.read(storage)
            if value != last { last = value; onEdit(value) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(onEdit: onEdit) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NotebookScrollView()
        scroll.editor.delegate = context.coordinator
        controller.editor = scroll.editor
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NotebookTextView else { return }
        let bridge = context.coordinator
        bridge.onEdit = onEdit
        guard bridge.last != value, !editor.hasMarkedText() else { return }
        bridge.programmatic = true
        defer { bridge.programmatic = false }
        let cursor = min(editor.selectedRange().location, value.text.utf16.count)
        editor.textStorage?.setAttributedString(NotebookTypography.render(value))
        editor.setSelectedRange(.init(location: cursor, length: 0))
        if value.text.isEmpty { editor.typingAttributes = NotebookTypography.attributes([]) }
        bridge.last = value
        editor.needsDisplay = true
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? NotebookTextView)?.delegate = nil
    }
}
