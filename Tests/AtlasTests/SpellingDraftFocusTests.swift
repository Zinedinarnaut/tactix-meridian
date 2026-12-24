import SwiftUI
import Testing
@testable import Atlas

@MainActor struct SpellingDraftFocusTests {
    @MainActor private final class Draft {
        var focused = false
    }

    private func settleResponderChange() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func emptyDraftTracksFocusBeforeTypingAndDoesNotReclaimItAfterHandoff() async throws {
        _ = NSApplication.shared
        let draft = Draft()
        let field = SpellingDraftEditor(text: .constant(""), focused: Binding(
            get: { draft.focused }, set: { draft.focused = $0 }
        ))
        let coordinator = field.makeCoordinator()
        let scroll = SpellingEditorScrollView()
        scroll.editor.delegate = coordinator
        let other = NSTextView(frame: NSRect(x: 0, y: 40, width: 280, height: 30))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        scroll.frame = NSRect(x: 0, y: 0, width: 280, height: 30)
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(other)

        try #require(window.makeFirstResponder(scroll.editor))
        await settleResponderChange()
        #expect(scroll.editor.string.isEmpty)
        #expect(window.firstResponder === scroll.editor)
        #expect(draft.focused && coordinator.lastFocusRequest)

        try #require(window.makeFirstResponder(other))
        await settleResponderChange()
        #expect(!draft.focused && !coordinator.lastFocusRequest)

        coordinator.updating = true
        _ = scroll.editor.applyExternalText("A new draft")
        coordinator.updating = false
        await settleResponderChange()
        #expect(window.firstResponder === other)
        #expect(!draft.focused && !coordinator.lastFocusRequest)
    }
}
