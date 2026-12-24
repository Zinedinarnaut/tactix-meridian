import AppKit
import SwiftUI

enum IslandActivity: Equatable {
    case idle, focus, download, assistant

    static func select(timer: Bool, downloading: Bool, generating: Bool) -> Self {
        if timer { return .focus }
        if downloading { return .download }
        if generating { return .assistant }
        return .idle
    }
}

struct IslandGeometry: Equatable {
    var cameraWidth: CGFloat
    var topHeight: CGFloat
    var hasCamera: Bool { cameraWidth > 0 }
    static let window = Self(cameraWidth: 0, topHeight: 34)
    static let expandedWidth: CGFloat = 660
    static let bodyWidth: CGFloat = 572
    static let bodyHeight: CGFloat = 148

    func size(open: Bool, activity: IslandActivity) -> CGSize {
        if open { return CGSize(width: Self.expandedWidth, height: max(topHeight, 42) + Self.bodyHeight + 29) }
        let extra: CGFloat = activity == .focus ? 230 : activity == .idle ? 84 : 162
        return CGSize(width: hasCamera ? cameraWidth + extra : 114, height: topHeight)
    }

    func frame(open: Bool, activity: IslandActivity, screen: CGRect, anchor: CGRect) -> CGRect {
        let size = size(open: open, activity: activity)
        let center = hasCamera ? screen.midX : anchor.midX
        let left = min(max(screen.minX, center - size.width / 2), screen.maxX - size.width)
        return CGRect(x: left.rounded(), y: (hasCamera ? screen.maxY : anchor.maxY) - size.height,
                      width: size.width, height: size.height)
    }
}

@MainActor struct AtlasIsland: View {
    let store: BrowserStore
    let assistant: AssistantStore
    let timer: AtlasFocusTimer
    private var options = IslandOptions()
    @State private var inToolbar = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activity = IslandActivity.select(
            timer: options.focus && timer.state != .ready,
            downloading: options.downloads && store.transferQueue.activeCount > 0,
            generating: options.assistant && (assistant.isSending || store.dot?.isRunning == true || store.dotUnread > 0))
        if !store.isPrivate && options.enabled && (!options.activitiesOnly || activity != .idle) {
            IslandAnchor(store: store, assistant: assistant, timer: timer, activity: activity,
                         hoverDelay: options.hover ? options.delay : nil, reduceMotion: reduceMotion, inToolbar: $inToolbar)
                .frame(width: inToolbar ? 114 : 1, height: WindowChromeMetrics.headerHeight)
        }
    }
}

enum IslandSection: String, CaseIterable {
    case home = "Overview", tools = "Workspace", timer = "Focus timer", downloads = "Downloads", assistant = "Dot"
    var icon: String {
        switch self {
        case .home: "house.fill"
        case .tools: "square.grid.2x2.fill"
        case .timer: "timer"
        case .downloads: "arrow.down.circle"
        case .assistant: "sparkles"
        }
    }
}

@MainActor @Observable final class IslandPresentation {
    var section = IslandSection.home
    var expanded = false
    var geometry = IslandGeometry.window
    var activity = IslandActivity.idle
    @ObservationIgnored var onResize: (() -> Void)?
    @ObservationIgnored var hoverDelay: Int?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var inside = false

    func pointer(_ present: Bool) {
        inside = present
        pending?.cancel()
        if present && (expanded || hoverDelay == nil) { return }
        guard present || expanded else { return }
        let delay = present ? (hoverDelay ?? 280) : 310
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(min(1000, max(0, delay)))) } catch { return }
            guard let self, inside == present else { return }
            if present { open() } else { close() }
        }
    }

    func open(_ tab: IslandSection? = nil) {
        pending?.cancel()
        if !expanded { section = tab ?? (activity == .focus ? .timer : .home) }
        else if let tab { section = tab }
        guard !expanded else { return }
        expanded = true
        onResize?()
    }

    func close() {
        pending?.cancel()
        guard expanded else { return }
        expanded = false
        onResize?()
    }

    func detach() {
        pending?.cancel()
        inside = false
        expanded = false
    }
}

/// A borderless, non-key panel lets the camera-area controls sit above the
/// menu bar without taking keyboard focus or expanding the browser's hit area.
@MainActor private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor private struct IslandAnchor: NSViewRepresentable {
    let store: BrowserStore
    let assistant: AssistantStore
    let timer: AtlasFocusTimer
    let activity: IslandActivity
    let hoverDelay: Int?
    let reduceMotion: Bool
    @Binding var inToolbar: Bool

    func makeNSView(context: Context) -> IslandAnchorView {
        let view = IslandAnchorView(frame: .zero)
        view.install(store: store, assistant: assistant, timer: timer)
        return view
    }
    func updateNSView(_ view: IslandAnchorView, context: Context) {
        view.placement = { value in if inToolbar != value { inToolbar = value } }
        view.reduceMotion = reduceMotion
        view.state.hoverDelay = hoverDelay
        if view.state.activity != activity { view.state.activity = activity }
        view.scheduleLayout()
    }
    static func dismantleNSView(_ view: IslandAnchorView, coordinator: ()) { view.detach() }
}

@MainActor final class IslandAnchorView: NSView {
    let state = IslandPresentation()
    var placement: ((Bool) -> Void)?
    var reduceMotion = false
    private var panel: IslandPanel?
    private var scheduled = false
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private weak var browser: BrowserStore?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); scheduleLayout() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); scheduleLayout() }

    func install(store: BrowserStore, assistant: AssistantStore, timer: AtlasFocusTimer) {
        browser = store
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.title = "Island"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = true
        panel.isExcludedFromWindowsMenu = true
        panel.isMovable = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        let host = NSHostingView(rootView: IslandSurface(state: state, store: store, assistant: assistant, timer: timer))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        state.onResize = { [weak self] in self?.place(animated: true) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let window else { hide(); return }
        let center = NotificationCenter.default
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didEndSheetNotification, NSWindow.willBeginSheetNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.willCloseNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    if [NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification,
                        NSWindow.willCloseNotification].contains(note.name) { self?.hide() }
                    else { self?.scheduleLayout() }
                }
            })
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleLayout() }
            })
        }
        scheduleLayout()
    }

    func scheduleLayout() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.place(animated: false)
        }
    }

    private func place(animated: Bool) {
        guard let panel, let window, window.isKeyWindow, window.isVisible, !window.isMiniaturized,
              window.attachedSheet == nil, NSApp.isActive, browser?.isPrivate == false,
              let screen = window.screen else { hide(); return }
        let height = screen.safeAreaInsets.top
        var geometry = IslandGeometry.window
        if height > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let camera = screen.frame.width - left.width - right.width
            if camera > 0, camera < 300 {
                geometry = IslandGeometry(cameraWidth: camera.rounded(.up), topHeight: height)
            }
        }
        placement?(!geometry.hasCamera)
        if state.geometry != geometry { state.geometry = geometry }
        let target = geometry.frame(open: state.expanded, activity: state.activity, screen: screen.frame,
                                    anchor: window.convertToScreen(convert(bounds, to: nil)))
        panel.level = geometry.hasCamera ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
        if !panel.isVisible || !animated || reduceMotion {
            if panel.frame != target { panel.setFrame(target, display: true) }
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = state.expanded ? 0.24 : 0.19
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if state.expanded && keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, state.expanded else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53 { state.close(); return nil }
                } else if event.window !== self.panel { state.close() }
                return event
            }
        } else if !state.expanded { removeMonitor() }
    }

    private func removeMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
    }

    private func hide() {
        removeMonitor()
        state.detach()
        panel?.orderOut(nil)
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    func detach() {
        stopObserving()
        state.onResize = nil
        hide()
        panel?.contentView = nil
        panel = nil
        placement = nil
    }

    #if ATLAS_ISOLATION_TEST
    var presentedFrame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }
    #endif
}
