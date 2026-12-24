import AppKit

/// TextKit draws the real weights, headings and inline styles. Source markers
/// are muted, not deleted, so editing, copy, selection and Dot agree on offsets.
@MainActor enum CanvasTypography {
    private static let textFont = NSFont.systemFont(ofSize: 16)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private static let marker = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let muted: [NSAttributedString.Key: Any] = [.font: marker, .foregroundColor: NSColor.tertiaryLabelColor]
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 3
        return style
    }()
    static var plain: [NSAttributedString.Key: Any] {
        [.font: textFont, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    static func style(_ storage: NSTextStorage, region: NSRange) {
        guard region.length > 0 else { return }
        let source = storage.string
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(plain, range: region)
        let lines = CanvasFormat.lines(source, in: region)
        for line in lines where line.prefix.count > 0 {
            storage.addAttributes(muted, range: line.marker)
            guard line.content.length > 0 else { continue }
            switch line.style {
            case .title, .heading, .subheading:
                let size: CGFloat = line.style == .title ? 26 : line.style == .heading ? 22 : 18
                let font = NSFont.systemFont(ofSize: size, weight: .semibold)
                storage.addAttribute(.font, value: font, range: line.content)
            case .quote:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line.content)
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: line.marker)
            case .task:
                if line.prefix.lowercased().contains("[x]") {
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                           .foregroundColor: NSColor.secondaryLabelColor], range: line.content)
                }
                fallthrough
            case .numbered, .list:
                storage.addAttributes([.font: textFont, .foregroundColor: NSColor.controlAccentColor], range: line.marker)
            default: break
            }
        }
        for span in CanvasFormat.inline(source, in: region) {
            storage.addAttributes(muted, range: NSRange(location: span.range.location, length: span.content.location - span.range.location))
            storage.addAttributes(muted, range: NSRange(location: NSMaxRange(span.content), length: NSMaxRange(span.range) - NSMaxRange(span.content)))
            switch span.style {
            case .bold, .italic:
                let trait: NSFontTraitMask = span.style == .bold ? .boldFontMask : .italicFontMask
                storage.enumerateAttribute(.font, in: span.content) { font, range, _ in
                    let styled = NSFontManager.shared.convert(font as? NSFont ?? textFont, toHaveTrait: trait)
                    storage.addAttribute(.font, value: styled, range: range)
                }
            case .strike:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            case .link:
                storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .foregroundColor: NSColor.linkColor], range: span.content)
            case .code:
                storage.addAttributes([.font: mono, .foregroundColor: NSColor.systemPurple,
                                       .backgroundColor: NSColor.systemPurple.withAlphaComponent(0.08)], range: span.content)
            default: break
            }
        }
    }
}

/// Editor-scoped shortcuts keep browser commands intact outside Canvas.
@MainActor final class CanvasTextView: NSTextView {
    var language: String?
    var format: ((CanvasFormat) -> Void)?
    var applyingFormat = false

    static func command(key: String, flags: NSEvent.ModifierFlags, language: String?) -> CanvasFormat? {
        let modifiers = flags.intersection([.command, .option, .shift, .control])
        if modifiers == .command {
            if key == "[" { return .outdent }
            if key == "]" { return .indent }
            if key == "/", CanvasFormat.commentPrefix(language) != nil { return .comment }
        }
        guard language == nil else { return nil }
        switch modifiers {
        case .command: return ["b": .bold, "i": .italic, "k": .link][key]
        case [.command, .option]: return ["0": .body, "1": .title, "2": .heading, "3": .subheading][key]
        case [.command, .shift]:
            return ["x": .strike, "c": .code, "7": .numbered, "&": .numbered,
                    "8": .list, "*": .list, "9": .quote, "(": .quote][key]
        default: return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(), let format,
           let key = event.charactersIgnoringModifiers?.lowercased(),
           let command = Self.command(key: key, flags: event.modifierFlags, language: language) {
            format(command)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertTab(_ sender: Any?) {
        guard language != nil, let format else { return super.insertTab(sender) }
        if selectedRange().length > 0 { format(.indent) }
        else { insertText("    ", replacementRange: selectedRange()) }
    }

    override func insertBacktab(_ sender: Any?) {
        guard language != nil, let format else { return super.insertBacktab(sender) }
        format(.outdent)
    }
}

@MainActor final class CanvasEditorHandle {
    weak var view: CanvasTextView?

    /// Use the native edit transaction so ⌘Z can undo a toolbar change without
    /// touching the preceding typing group or the browser's global undo stack.
    func apply(from source: String, to result: String, selection: NSRange, label: String) throws {
        guard let view, let storage = view.textStorage, !view.hasMarkedText(),
              view.string.utf8.elementsEqual(source.utf8) else { throw CanvasEditError.stale }
        guard !source.utf8.elementsEqual(result.utf8) else { return }
        let prefix = source.commonPrefix(with: result, options: .literal)
        let old = source.dropFirst(prefix.count), new = result.dropFirst(prefix.count)
        var suffix = 0
        for (a, b) in zip(old.reversed(), new.reversed()) {
            guard a.utf8.elementsEqual(b.utf8) else { break }
            suffix += 1
        }
        let target = NSRange(location: prefix.utf16.count, length: old.dropLast(suffix).utf16.count)
        let replacement = String(new.dropLast(suffix))
        view.applyingFormat = true
        defer { view.applyingFormat = false }
        view.window?.makeFirstResponder(view)
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: target, replacementString: replacement) else { throw CanvasEditError.stale }
        storage.replaceCharacters(in: target, with: replacement)
        view.didChangeText()
        view.setSelectedRange(selection)
        view.scrollRangeToVisible(selection)
        view.breakUndoCoalescing()
        view.undoManager?.setActionName(label)
    }
}
