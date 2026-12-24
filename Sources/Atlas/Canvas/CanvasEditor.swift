import AppKit
import SwiftUI

/// TextKit owns editing, input methods, undo groups, find, and selection.
/// Only the original plain text is ever saved or sent to Dot.
struct CanvasEditor: NSViewRepresentable {
    let text: String
    let language: String?
    @Binding var selection: NSRange
    let highlights: [NSRange]
    let handle: CanvasEditorHandle
    let format: ((CanvasFormat) -> Void)?
    let edit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CanvasTextView.scrollableTextView()
        guard let view = scroll.documentView as? CanvasTextView else { return scroll }
        handle.view = view
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 18, height: 18)
        view.setAccessibilityLabel("Canvas editor")
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? CanvasTextView else { return }
        view.language = language
        view.format = format
        context.coordinator.update(self, view: view)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? CanvasTextView)?.format = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: CanvasEditor
        private var updating = false
        private var initialized = false
        private var pendingPaint: Task<Void, Never>?
        private let edits = UndoManager()

        init(_ owner: CanvasEditor) { self.owner = owner }

        func undoManager(for view: NSTextView) -> UndoManager? { edits }

        func update(_ new: CanvasEditor, view: NSTextView) {
            let modeChanged = !initialized || owner.language != new.language
            let highlightsChanged = owner.highlights != new.highlights
            owner = new
            guard !view.hasMarkedText() else { return }
            updating = true
            defer { updating = false }
            let replaced = !view.string.utf8.elementsEqual(new.text.utf8)
            if replaced {
                // Old inverse ranges are invalid after a version switch.
                // This manager belongs only to this editor.
                edits.removeAllActions()
                view.string = new.text
            }
            if modeChanged {
                let code = new.language != nil
                view.font = code ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 16)
                view.textColor = .textColor
                view.isAutomaticQuoteSubstitutionEnabled = !code
                view.isAutomaticDashSubstitutionEnabled = !code
                view.isAutomaticSpellingCorrectionEnabled = false
                view.isContinuousSpellCheckingEnabled = !code
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = code ? 3 : 5
                paragraph.defaultTabInterval = code ? 32 : 48
                paragraph.tabStops = []
                view.defaultParagraphStyle = paragraph
                if view.string.utf16.count > 0 {
                    view.textStorage?.addAttribute(.paragraphStyle, value: paragraph,
                                                   range: NSRange(location: 0, length: view.string.utf16.count))
                }
            }
            if view.selectedRange() != new.selection, Range(new.selection, in: new.text) != nil {
                view.setSelectedRange(new.selection)
                view.scrollRangeToVisible(NSRange(location: new.selection.location, length: 0))
            }
            if modeChanged || replaced || highlightsChanged {
                pendingPaint?.cancel()
                paint(view)
            }
            initialized = true
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let view = notification.object as? CanvasTextView, !view.hasMarkedText() else { return }
            if !view.applyingFormat {
                owner.edit(view.string)
                owner.selection = view.selectedRange()
            }
            pendingPaint?.cancel()
            pendingPaint = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(105))
                guard !Task.isCancelled, let view, !view.hasMarkedText() else { return }
                self?.paint(view)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? CanvasTextView,
                  !view.applyingFormat, !view.hasMarkedText() else { return }
            if owner.selection != view.selectedRange() { owner.selection = view.selectedRange() }
        }

        private func paint(_ view: NSTextView) {
            guard let layout = view.layoutManager else { return }
            let text = view.string
            let all = NSRange(location: 0, length: text.utf16.count)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            if owner.language == nil, let storage = view.textStorage {
                let start = max(0, view.selectedRange().location - 32_000)
                let visible = NSRange(location: start, length: min(64_000, all.length - start))
                CanvasTypography.style(storage, region: (text as NSString).lineRange(for: visible))
                view.typingAttributes = CanvasTypography.plain
            } else if all.length <= 64_000 {
                for (expression, color) in Self.code {
                    var budget = 1_500
                    expression.enumerateMatches(in: text, range: all) { match, _, stop in
                        if let match {
                            let comment = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound
                            layout.addTemporaryAttribute(.foregroundColor, value: comment ? NSColor.systemGreen : color,
                                                         forCharacterRange: match.range)
                            budget -= 1
                            if budget <= 0 { stop.pointee = true }
                        }
                    }
                }
            }
            for mark in owner.highlights where Range(mark, in: text) != nil {
                layout.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.17),
                                             forCharacterRange: mark)
            }
        }


        private static let code: [(NSRegularExpression, NSColor)] = [
            (try! NSRegularExpression(pattern: #"\b(?:class|func|if|else|return|while|for|in|of|new|let|var|async|await|function|const|export|import|public|private|struct|enum|interface|guard|case|switch|def|from|as|pass|and|or|not|match|type|try|except|catch|throw|throws|fn|impl|mut|pub|use|static|void|int|bool|string|self|this|true|false|null|nil|None|True|False)\b"#), .systemPurple),
            (try! NSRegularExpression(pattern: #"\b(?:[0-9]+(?:\.[0-9]+)?|0x[0-9a-fA-F]+)\b"#), .systemBlue),
            (try! NSRegularExpression(pattern: #"\b[A-Za-z_]\w*(?=\()"#), .systemTeal),
            (try! NSRegularExpression(pattern: #"(?m)(//.*$|^[ \t]*#.*$)|"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`\n]*`"#), .systemOrange)
        ]
    }
}
