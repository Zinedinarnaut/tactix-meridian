import SwiftUI
import QuartzCore

/// The surface is exactly the image's 4:3 rectangle. Local key events are
/// handled only by this first responder, never by an app-wide event monitor.
struct DotBrowserSurface: View {
    let session: DotBrowserSession
    let tabs: DotBrowserTabs
    let focusRequest: Int

    var body: some View {
        ZStack {
            DotBrowserPixels(session: session)
            DotBrowserResponder(session: session, tabs: tabs, focusRequest: focusRequest)
        }
    }
}

/// Changing pixels must not invalidate the tab strip, input responder, geometry
/// or controls. The session separately observes connection and title changes.
private struct DotBrowserPixels: NSViewRepresentable {
    let session: DotBrowserSession

    final class Coordinator {
        weak var session: DotBrowserSession?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = CALayer()
        view.layer?.contentsGravity = .resize
        view.layer?.actions = ["contents": NSNull()]
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer else { return }
        if context.coordinator.session !== session {
            context.coordinator.session?.detachDisplay(layer)
            context.coordinator.session = session
        }
        session.attachDisplay(layer)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let layer = view.layer { coordinator.session?.detachDisplay(layer) }
        view.layer?.contents = nil
    }
}

private struct DotBrowserResponder: NSViewRepresentable {
    let session: DotBrowserSession
    let tabs: DotBrowserTabs
    let focusRequest: Int

    func makeNSView(context: Context) -> DotBrowserInput {
        let view = DotBrowserInput()
        view.setAccessibilityLabel("Cloud browser")
        view.setAccessibilityHelp("Click to take control. Typing in this view goes to Dot Cloud.")
        return view
    }
    func updateNSView(_ view: DotBrowserInput, context: Context) {
        view.session = session
        view.tabs = tabs
        view.revision = session.revision
        view.setAccessibilityValue(session.title)
        if tabs.hasControl {
            view.yieldFocus()
        } else if view.focusRequest != focusRequest {
            view.focusRequest = focusRequest
            view.window?.makeFirstResponder(view)
        }
    }
    static func dismantleNSView(_ view: DotBrowserInput, coordinator: ()) {
        view.yieldFocus()
        view.session = nil
        view.tabs = nil
    }
}

/// Accumulate trackpad movement. X11 otherwise treats each tiny delta as
/// an entire wheel notch, even during slow momentum scrolling.
struct DotBrowserWheel {
    private var pixels: CGFloat = 0
    private var direction = 0

    mutating func consume(delta: CGFloat, precise: Bool, height: CGFloat) -> Int {
        guard height.isFinite, height > 0, delta.isFinite, delta != 0 else { return 0 }
        let sign = delta > 0 ? -1 : 1
        if !precise {
            self = Self()
            return sign * Int(ceil(min(15, abs(delta) * 45 / 96))) * 96
        }
        if sign != direction {
            direction = sign
            pixels = 72 // First notch after 24 pixels, then every 96 pixels.
        }
        pixels = min(1440, pixels + abs(delta) * 768 / height)
        let ticks = Int(pixels / 96)
        pixels -= CGFloat(ticks * 96)
        return sign * ticks * 96
    }
}

final class DotBrowserInput: NSView, NSTextInputClient {
    weak var session: DotBrowserSession?
    weak var tabs: DotBrowserTabs?
    var revision = 0
    var focusRequest = 0
    private var tracking: NSTrackingArea?
    private var pressed: Set<Int> = []
    private var lastPoint = (x: 0, y: 0)
    private var wheel = DotBrowserWheel()
    private var marked = ""
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { active }

    static func point(_ position: CGPoint, in size: CGSize) -> (x: Int, y: Int)? {
        guard size.width > 0, size.height > 0, position.x >= 0, position.y >= 0,
              position.x < size.width, position.y < size.height else { return nil }
        return (min(1023, Int(1024 * position.x / size.width)), min(767, Int(768 * position.y / size.height)))
    }

    private var active: Bool {
        guard let tabs, let session else { return false }
        return tabs.isPresented && tabs.selected === session && session.revision == revision && session.acceptsInput
    }
    private var focused: Bool { active && window?.firstResponder === self }

    func yieldFocus() {
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        pressed.removeAll()
        wheel = DotBrowserWheel()
        unmarkText()
    }

    override func resignFirstResponder() -> Bool {
        releaseButtons()
        unmarkText()
        return super.resignFirstResponder()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // The .inVisibleRect area follows resizing automatically.
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private func location(_ event: NSEvent, clamp: Bool = false) -> (x: Int, y: Int)? {
        guard active, bounds.width > 0, bounds.height > 0 else { return nil }
        var p = convert(event.locationInWindow, from: nil)
        if clamp {
            p.x = min(max(0, p.x), bounds.width.nextDown)
            p.y = min(max(0, p.y), bounds.height.nextDown)
        }
        return Self.point(p, in: bounds.size)
    }

    private func pointer(_ event: NSEvent, _ phase: DotBrowserCommand.Phase, _ button: Int) {
        if phase == .move, tabs?.hasControl != false { return }
        guard (0...2).contains(button), let point = location(event, clamp: pressed.contains(button)) else { return }
        switch phase {
        case .down:
            tabs?.takeOver()
            window?.makeFirstResponder(self)
            pressed.insert(button)
        case .up:
            guard pressed.remove(button) != nil else { return }
        case .move: break
        }
        lastPoint = point
        session?.input(.pointer(x: point.x, y: point.y, phase: phase, button: button))
    }

    private func releaseButtons() {
        if active {
            for button in pressed {
                session?.input(.pointer(x: lastPoint.x, y: lastPoint.y, phase: .up, button: button))
            }
        }
        pressed.removeAll()
    }

    override func mouseDown(with event: NSEvent) { pointer(event, .down, 0) }
    override func mouseDragged(with event: NSEvent) { pointer(event, .move, 0) }
    override func mouseUp(with event: NSEvent) { pointer(event, .up, 0) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, .down, 2) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event, .move, 2) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, .up, 2) }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { pointer(event, .down, 1) } }
    override func otherMouseDragged(with event: NSEvent) { if event.buttonNumber == 2 { pointer(event, .move, 1) } }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { pointer(event, .up, 1) } }
    override func mouseMoved(with event: NSEvent) { pointer(event, .move, 0) }

    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) { wheel = DotBrowserWheel() }
        guard let p = location(event), event.scrollingDeltaY != 0 else { return }
        if tabs?.hasControl == true, !event.momentumPhase.isEmpty { return }
        let dy = wheel.consume(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                               height: bounds.height)
        guard dy != 0 else { return }
        tabs?.takeOver()
        session?.input(.scroll(x: p.x, y: p.y, dy: dy))
    }

    private static let specials: [UInt16: String] = [
        36: "Return", 76: "Return", 51: "BackSpace", 117: "Delete", 48: "Tab", 53: "Escape",
        123: "Left", 124: "Right", 125: "Down", 126: "Up", 115: "Home", 119: "End",
        116: "Page_Up", 121: "Page_Down", 122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11"
    ]
    private static let symbols = [
        "=": "equal", "+": "plus", "-": "minus", ",": "comma", ".": "period", "/": "slash",
        "[": "bracketleft", "]": "bracketright", "\\": "backslash", "'": "apostrophe",
        ";": "semicolon", "`": "grave", " ": "space"
    ]

    static func shortcut(_ event: NSEvent) -> DotBrowserCommand? {
        let flags = event.modifierFlags
        let mask = (flags.contains(.shift) ? 1 : 0) | (flags.contains(.control) ? 2 : 0)
                 | (flags.contains(.option) ? 4 : 0) | (flags.contains(.command) ? 8 : 0)
        if let key = specials[event.keyCode] { return .key(key, modifiers: mask) }
        guard mask & 14 != 0, let key = event.charactersIgnoringModifiers?.lowercased(), key.utf8.count == 1 else { return nil }
        if flags.contains(.command) {
            // Leave application and OS shortcuts alone. Cmd+C/V refer to
            // Chromium’s own clipboard only, never to the Mac pasteboard.
            guard "1234567890acdfgklnrtvwxzy=+-,./[]".contains(key) else { return nil }
        }
        if let symbol = symbols[key] { return .key(symbol, modifiers: mask) }
        guard key.first?.isLetter == true || key.first?.isNumber == true else { return nil }
        return .key(key, modifiers: mask)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard focused, event.type == .keyDown, !event.modifierFlags.isDisjoint(with: [.command, .control]),
              let event = Self.shortcut(event) else { return super.performKeyEquivalent(with: event) }
        tabs?.takeOver()
        session?.input(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard focused else { return super.keyDown(with: event) }
        tabs?.takeOver()
        if !marked.isEmpty { interpretKeyEvents([event]); return }
        if let command = Self.shortcut(event) {
            session?.input(command)
        } else if event.modifierFlags.isDisjoint(with: [.control, .command]) {
            interpretKeyEvents([event])
        } else {
            super.keyDown(with: event)
        }
    }

    // Native input methods commit text once. Marked text stays in this view
    // until committed and is discarded whenever the remote view loses focus.
    func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
        guard focused, let value = (string as? NSAttributedString)?.string ?? string as? String,
              (1...2048).contains(value.utf8.count), !value.contains("\0") else { return }
        tabs?.takeOver()
        session?.input(.text(value))
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }
    func unmarkText() { marked = "" }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { .init(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { .init(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let point = CGPoint(x: CGFloat(lastPoint.x) * bounds.width / 1024, y: CGFloat(lastPoint.y) * bounds.height / 768)
        return window?.convertToScreen(convert(NSRect(origin: point, size: CGSize(width: 1, height: 18)), to: nil)) ?? .zero
    }
}
