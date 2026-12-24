import AppKit
import SwiftUI

/// The menu and its submenus float above the native Chromium view. Attaching
/// each to its parent window lets AppKit move the whole group during a drag.
struct ProfileDropdown<Content: View>: NSViewRepresentable {
    @Binding var presented: Bool
    var submenu = false
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.identifier = NSUserInterfaceItemIdentifier(submenu ? "AtlasProfileSubmenu" : "AtlasProfileAnchor")
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) { view.update(self) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.hide() }

    final class Anchor: NSView {
        private var panel: ProfileMenuWindow?
        private var events: Any?
        private var observers: [NSObjectProtocol] = []
        private var dismiss: (() -> Void)?
        private var submenu = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(_ menu: ProfileDropdown) {
            guard menu.presented, let owner = window else { hide(); return }
            if let host = panel?.contentView as? NSHostingView<Content> {
                host.rootView = menu.content()
                return
            }

            let panel = ProfileMenuWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.animationBehavior = .none
            panel.appearance = effectiveAppearance
            let host = NSHostingView(rootView: menu.content())
            host.sizingOptions = [.intrinsicContentSize]
            panel.contentView = host
            self.panel = panel
            submenu = menu.submenu
            dismiss = { menu.presented = false }
            position()
            owner.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            panel.cancel = { [weak self] in self?.dismiss?() }

            events = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.closeIfOutside(event) }
                return event
            }
            let center = NotificationCenter.default
            for event in [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification,
                          NSWindow.willMiniaturizeNotification, NSWindow.willStartLiveResizeNotification,
                          NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
                let object: AnyObject = event == NSApplication.didResignActiveNotification ? NSApp : owner
                observers.append(center.addObserver(forName: event, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss?() }
                })
            }
        }

        private func closeIfOutside(_ event: NSEvent) {
            // A child menu is part of its parent's click target. Let the anchor
            // button handle its own second click so it doesn't reopen the menu.
            var target = event.window
            while let current = target {
                if current === panel { return }
                target = current.parent
            }
            if event.window === window && bounds.contains(convert(event.locationInWindow, from: nil)) { return }
            dismiss?()
        }

        private func position() {
            guard let panel, let window, let size = panel.contentView?.fittingSize else { return }
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let screen = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 5, dy: 5)
            let left = window.frame.minX - size.width - 4
            let x = submenu ? (left < screen.minX ? window.frame.maxX + 4 : left) : anchor.maxX - size.width
            let top = submenu ? anchor.maxY + 7 : anchor.minY - 4
            let origin = NSPoint(x: max(screen.minX, min(x, screen.maxX - size.width)),
                                 y: max(screen.minY, min(top, screen.maxY) - size.height))
            panel.setFrame(NSRect(origin: origin, size: size).integral, display: true)
        }

        func hide() {
            if let events { NSEvent.removeMonitor(events); self.events = nil }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            dismiss = nil
            guard let panel else { return }
            let owner = panel.parent
            let returnFocus = panel.isKeyWindow && NSApp.isActive
            owner?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
            self.panel = nil
            if returnFocus, owner?.isVisible == true { owner?.makeKey() }
        }
    }
}

private final class ProfileMenuWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var cancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func performClose(_ sender: Any?) { cancel?() }
}

extension View {
    func profileMenuSurface(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius, style: .continuous)
        return padding(7).frame(width: width).background(AtlasTheme.chrome, in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7).allowsHitTesting(false) }
    }
}
