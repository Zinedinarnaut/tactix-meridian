import SwiftUI
import AppKit
import Combine

private extension Notification.Name {
    static let ctOSWindowChromeConfigured = Notification.Name("ctOS.WindowChromeConfigured")
}

struct WindowBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowConfigurationView(frame: .zero) }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowConfigurationView)?.configureWindow()
    }
    private final class WindowConfigurationView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }
        func configureWindow() {
            guard let window else { return }
            let chromeChanged = window.titleVisibility != .hidden || !window.titlebarAppearsTransparent || !window.styleMask.contains(.fullSizeContentView)
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            window.isMovableByWindowBackground = false
            window.backgroundColor = .windowBackgroundColor
            window.minSize = NSSize(width: 860, height: 620)
            if chromeChanged { NotificationCenter.default.post(name: .ctOSWindowChromeConfigured, object: window) }
        }
    }
}

enum WindowChromeMetrics {
    static let headerHeight: CGFloat = 44
    static let reservedLeading: CGFloat = 87
    static let buttonLeading: [CGFloat] = [16, 36, 56]
}

enum WindowControlGeometry {
    /// AppKit handles flipped content/titlebar coordinates and nonzero origins.
    /// Keep the native button size; align only its origin to the backing grid.
    static func frame(size: NSSize, leading: CGFloat, anchor: NSView, parent: NSView) -> NSRect {
        let center = parent.convert(NSPoint(x: anchor.bounds.minX + leading + size.width / 2,
                                           y: anchor.bounds.midY), from: anchor)
        var origin = NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        if parent.window != nil {
            let backing = parent.convertToBacking(origin)
            origin = parent.convertFromBacking(NSPoint(x: backing.x.rounded(), y: backing.y.rounded()))
        }
        return NSRect(origin: origin, size: size)
    }
}

/// Place behind the actual 44-point SwiftUI header, not behind the whole window.
/// The representable never participates in hit testing or replaces native buttons.
struct WindowTabStripAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AnchorView() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? AnchorView)?.scheduleAlignment() }
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) { (nsView as? AnchorView)?.detach() }

    private final class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        private var observations: [NSObjectProtocol] = []
        private var parentObservations: [NSObjectProtocol] = []
        private struct ViewReference { weak var view: NSView? }
        private var observedTitlebarViews: [ViewReference] = []
        private var alignmentPending = false
        private var fullScreenTransition = false
        private var active = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            active = true
            let center = NotificationCenter.default
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                         NSWindow.didChangeBackingPropertiesNotification, NSWindow.didChangeScreenNotification,
                         NSWindow.didBecomeKeyNotification, .ctOSWindowChromeConfigured] {
                observations.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scheduleAlignment() }
                })
            }
            for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
                observations.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fullScreenTransition = true }
                })
            }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observations.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fullScreenTransition = false; self?.scheduleAlignment() }
                })
            }
            scheduleAlignment()
        }
        override func layout() { super.layout(); scheduleAlignment() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); scheduleAlignment() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); scheduleAlignment() }
        func detach() {
            for observation in observations + parentObservations { NotificationCenter.default.removeObserver(observation) }
            observations.removeAll(); parentObservations.removeAll(); observedTitlebarViews.removeAll()
            fullScreenTransition = false
            active = false
        }
        func scheduleAlignment() {
            guard active, window != nil, !alignmentPending else { return }
            alignmentPending = true
            // AppKit and SwiftUI finish their own titlebar/content layout first.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.alignmentPending = false
                self.alignButtons()
            }
        }
        private func alignButtons() {
            guard active, let window, bounds.width > 0, bounds.height > 0,
                  !fullScreenTransition, !window.styleMask.contains(.fullScreen) else { return }
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            let buttons = kinds.compactMap { window.standardWindowButton($0) }
            let parents = buttons.compactMap(\.superview).reduce(into: [NSView]()) { result, parent in
                if !result.contains(where: { $0 === parent }) { result.append(parent) }
            }
            observeTitlebarViews(parents + buttons)
            for (kind, leading) in zip(kinds, WindowChromeMetrics.buttonLeading) {
                guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
                let frame = WindowControlGeometry.frame(size: button.frame.size, leading: leading, anchor: self, parent: parent)
                if button.frame.origin != frame.origin { button.setFrameOrigin(frame.origin) }
            }
        }
        private func observeTitlebarViews(_ views: [NSView]) {
            guard views.count != observedTitlebarViews.count || zip(views, observedTitlebarViews).contains(where: { $0 !== $1.view }) else { return }
            for observation in parentObservations { NotificationCenter.default.removeObserver(observation) }
            parentObservations.removeAll(); observedTitlebarViews = views.map { ViewReference(view: $0) }
            for view in views {
                view.postsFrameChangedNotifications = true
                view.postsBoundsChangedNotifications = true
                for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
                    parentObservations.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.scheduleAlignment() }
                    })
                }
            }
        }
    }
}

/// Use only behind otherwise empty header space, never over tabs or controls.
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen) else { return }
                window.performZoom(nil)
            } else if event.clickCount == 1 {
                window.performDrag(with: event)
            }
        }
    }
}

struct ChromiumSurface: NSViewRepresentable {
    var store: BrowserStore
    var tab: BrowserTab
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        guard store.tabs.contains(where: { $0 === tab }) else { return container }
        let engine = store.engine(for: tab)
        engine.removeFromSuperview()
        engine.frame = container.bounds
        engine.autoresizingMask = [.width, .height]
        container.addSubview(engine)
        return container
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard store.tabs.contains(where: { $0 === tab }) else {
            nsView.subviews.forEach { $0.removeFromSuperview() }; return
        }
        let engine = store.engine(for: tab)
        if engine.superview !== nsView {
            nsView.subviews.forEach { $0.removeFromSuperview() }
            engine.removeFromSuperview(); engine.frame = nsView.bounds
            engine.autoresizingMask = [.width, .height]; nsView.addSubview(engine)
        }
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        nsView.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// SwiftUI can lose a focused scene value while an AppKit page has focus.
/// Register the existing window anchor for regular and private windows alike.
/// This table must not keep a closed window or private profile alive.
@MainActor final class BrowserCommandTarget: ObservableObject {
    static let shared = BrowserCommandTarget()
    private let stores = NSMapTable<NSWindow, BrowserStore>.weakToWeakObjects()
    private var keyChange: AnyCancellable?
    // Atlas launches a browser scene. During a key-window handover keep the
    // last command set until there is an actual window to replace it.
    @Published private(set) var browserIsKey = true
    @Published private(set) var regularBrowserIsKey = false

    private init() {
        keyChange = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshMenu() }
    }

    func move(_ store: BrowserStore, from old: NSWindow?, to new: NSWindow?) {
        if let old, stores.object(forKey: old) === store { stores.removeObject(forKey: old) }
        if let new { stores.setObject(store, forKey: new) }
        // An anchor can attach during a SwiftUI update or after didBecomeKey.
        DispatchQueue.main.async { [weak self] in self?.refreshMenu() }
    }

    private func refreshMenu() {
        guard let window = NSApp?.keyWindow, window.sheetParent == nil, window.attachedSheet == nil else { return }
        let store = browser(in: window)
        let active = store != nil
        if browserIsKey != active { browserIsKey = active }
        let regular = store?.isPrivate == false
        if regularBrowserIsKey != regular { regularBrowserIsKey = regular }
    }

    func browser(in window: NSWindow?) -> BrowserStore? {
        guard let window, window.sheetParent == nil, window.attachedSheet == nil,
              let store = stores.object(forKey: window), store.browserWindow === window else { return nil }
        return store
    }

    // Menu labels may lag a key-window transition by a run-loop turn. Resolve
    // the action again at dispatch, never against a previously focused profile.
    func closeItem(in window: NSWindow?) {
        guard let window, window.attachedSheet == nil, window.sheetParent == nil else { return }
        if let store = browser(in: window) {
            store.closeTab(store.selection)
        } else if !browserIsKey {
            window.performClose(nil)
        }
    }
}
