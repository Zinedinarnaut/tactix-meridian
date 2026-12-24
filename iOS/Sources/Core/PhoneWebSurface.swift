import SwiftUI
import WebKit
#if DEBUG
import OSLog

enum PhoneRefreshTrace {
    private static let logger = Logger(subsystem: "com.ziz.ctos.browser.ios", category: "PullRefresh")
    static func event(_ message: String) { logger.notice("\(message, privacy: .public)") }
}
#endif

@MainActor struct PhoneWebSurface: UIViewRepresentable {
    let browser: PhoneBrowserStore
    let tab: PhoneBrowserTab
    var isVisible = true
    var allowsToolbarHiding = true
    var toolbarResetID: UUID?
    var onToolbarVisibilityChange: (Bool) -> Void = { _ in }
    func makeUIView(context: Context) -> PhoneWebContainer { let view = PhoneWebContainer(); show(in: view); return view }
    func updateUIView(_ view: PhoneWebContainer, context: Context) { show(in: view) }
    static func dismantleUIView(_ view: PhoneWebContainer, coordinator: ()) { view.clear() }
    private func show(in view: PhoneWebContainer) {
        guard browser.isProfileActive, browser.tabs.contains(where: { $0 === tab }) else { view.clear(); return }
        let web = browser.ensureWebView(for: tab)
        view.show(web, coordinator: tab.bridge, visible: isVisible, allowsToolbarHiding: allowsToolbarHiding,
                  toolbarResetID: toolbarResetID, onToolbarVisibilityChange: onToolbarVisibilityChange)
    }
}

/// Retained tabs keep their WebKit state, but detached surfaces never keep a refresh running.
@MainActor final class PhoneWebContainer: UIView {
    private weak var coordinator: PhoneWebCoordinator?
    private var surfaceVisible = true
    private var onToolbarVisibilityChange: ((Bool) -> Void)?
    func show(_ web: WKWebView, coordinator: PhoneWebCoordinator?, visible: Bool, allowsToolbarHiding: Bool,
              toolbarResetID: UUID?, onToolbarVisibilityChange: @escaping (Bool) -> Void) {
        surfaceVisible = visible
        if web.superview !== self {
            clear()
            self.coordinator = coordinator
            web.frame = bounds; web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(web)
        }
        self.onToolbarVisibilityChange = onToolbarVisibilityChange
        coordinator?.setToolbarVisibilityHandler(allowsHiding: allowsToolbarHiding, resetID: toolbarResetID) { [weak self] hidden in
            self?.onToolbarVisibilityChange?(hidden)
        }
        coordinator?.setSurfaceVisible(surfaceVisible && window != nil)
    }
    func clear() {
        coordinator?.setSurfaceVisible(false); coordinator?.setToolbarVisibilityHandler(allowsHiding: false, handler: nil)
        coordinator = nil; onToolbarVisibilityChange = nil
        subviews.forEach { $0.removeFromSuperview() }
    }
    override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.setSurfaceVisible(surfaceVisible && window != nil) }
}

@MainActor final class PhoneWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private weak var browser: PhoneBrowserStore?
    private weak var tab: PhoneBrowserTab?
    private var observations: [NSKeyValueObservation] = []
    private weak var webView: WKWebView?
    private var refreshControl: UIRefreshControl?
    private let refreshIndicator = PhoneRefreshIndicatorView()
    private var pullBaselineInsetTop: CGFloat?
    private var pullGestureActive = false
    private(set) var isSurfaceVisible = false
    private var refreshTask: Task<Void, Never>?
    private let refreshSession = PhoneRefreshSession()
    private var refreshNavigation: (navigation: WKNavigation, token: UUID)?
    private var scrollChrome = PhoneScrollChromeState()
    private var toolbarVisibilityHandler: ((Bool) -> Void)?
    private var allowsToolbarHiding = true
    private var toolbarDelivery = UUID()
    private var toolbarResetID: UUID?
    #if DEBUG
    private var tracedOverscroll = false
    #endif
    init(browser: PhoneBrowserStore, tab: PhoneBrowserTab) { self.browser = browser; self.tab = tab }
    func invalidate() {
        cancelRefresh(); observations.removeAll()
        #if DEBUG
        webView?.scrollView.panGestureRecognizer.removeTarget(self, action: #selector(tracePan(_:)))
        #endif
        refreshControl?.removeTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        webView?.scrollView.panGestureRecognizer.removeTarget(self, action: #selector(refreshPanChanged(_:)))
        refreshIndicator.invalidate(); refreshIndicator.removeFromSuperview()
        toolbarDelivery = UUID(); scrollChrome.reset(); toolbarVisibilityHandler = nil
        if webView?.scrollView.refreshControl === refreshControl { webView?.scrollView.refreshControl = nil }
        refreshControl = nil; webView = nil
    }
    func setSurfaceVisible(_ visible: Bool) {
        #if DEBUG
        let changed = isSurfaceVisible != visible || refreshControl?.isEnabled != visible
        #endif
        isSurfaceVisible = visible
        refreshControl?.isEnabled = visible
        refreshIndicator.setActive(visible)
        if !visible {
            toolbarDelivery = UUID(); scrollChrome.reset()
            pullGestureActive = false; pullBaselineInsetTop = nil; cancelRefresh()
        }
        #if DEBUG
        if changed { traceState("visibility") }
        #endif
    }
    func setToolbarVisibilityHandler(allowsHiding: Bool, resetID: UUID? = nil, handler: ((Bool) -> Void)?) {
        toolbarVisibilityHandler = handler
        if toolbarResetID != resetID {
            toolbarResetID = resetID
            toolbarDelivery = UUID(); scrollChrome.reset()
        }
        if allowsToolbarHiding != allowsHiding {
            allowsToolbarHiding = allowsHiding
            #if DEBUG
            PhoneRefreshTrace.event("toolbarHidingEnabled=\(allowsHiding)")
            #endif
            resetScrollChrome()
        }
    }
    private func resetScrollChrome() {
        let wasHidden = scrollChrome.isHidden
        toolbarDelivery = UUID(); scrollChrome.reset()
        if wasHidden { deliverToolbarVisibility(false) }
    }
    private func deliverToolbarVisibility(_ hidden: Bool) {
        let delivery = UUID(); toolbarDelivery = delivery
        // Offset KVO may be delivered during layout. Publish only after that update has finished.
        Task { @MainActor [weak self] in
            guard let self, self.toolbarDelivery == delivery, self.scrollChrome.isHidden == hidden,
                  self.isSurfaceVisible, let browser = self.browser, let tab = self.tab, let web = self.webView,
                  web.window != nil, browser.isProfileActive, browser.selection == tab.id, browser.owns(tab, web: web) else { return }
            self.toolbarVisibilityHandler?(hidden)
        }
    }
    private func updateScrollChrome() {
        guard isSurfaceVisible, allowsToolbarHiding, let web = webView, web.window != nil,
              let browser, let tab, browser.isProfileActive, browser.selection == tab.id,
              browser.owns(tab, web: web) else { return }
        let scroll = web.scrollView
        let sample = PhoneScrollChromeState.Sample(offsetY: scroll.contentOffset.y,
            contentHeight: scroll.contentSize.height, viewportHeight: scroll.bounds.height,
            topInset: scroll.adjustedContentInset.top, bottomInset: scroll.adjustedContentInset.bottom,
            isUserScrolling: scroll.isDragging || scroll.isDecelerating,
            isRefreshing: refreshControl?.isRefreshing == true, isZooming: scroll.isZooming || scroll.isZoomBouncing)
        if let hidden = scrollChrome.update(sample) {
            #if DEBUG
            PhoneRefreshTrace.event("toolbarVisibility hidden=\(hidden)")
            #endif
            deliverToolbarVisibility(hidden)
        }
    }
    func cancelRefresh() {
        refreshSession.cancel(); refreshTask?.cancel(); refreshTask = nil; refreshNavigation = nil
        refreshIndicator.finish(); refreshControl?.endRefreshing()
    }
    private func finishRefresh(_ token: UUID) {
        guard refreshSession.finish(token) else { return }
        refreshTask?.cancel(); refreshTask = nil; refreshNavigation = nil
        refreshIndicator.finish(); refreshControl?.endRefreshing()
    }
    private func finishRefresh(navigation: WKNavigation?) {
        guard let navigation, let refreshing = refreshNavigation, refreshing.navigation === navigation else { return }
        finishRefresh(refreshing.token)
    }
    @objc private func pulledToRefresh(_ sender: UIRefreshControl) {
        #if DEBUG
        traceState("valueChanged")
        #endif
        guard isSurfaceVisible, let web = webView, web.window != nil, let browser, let tab,
              sender === refreshControl else { sender.endRefreshing(); return }
        guard refreshTask == nil, refreshNavigation == nil, let token = refreshSession.begin() else { return }
        resetScrollChrome()
        refreshIndicator.beginLoading()
        refreshTask = Task { [weak self, weak web, weak tab] in
            guard let self, let web, let tab else { sender.endRefreshing(); return }
            let navigation = await browser.pullToRefresh(tab, web: web)
            guard self.refreshSession.contains(token), !Task.isCancelled else { return }
            self.refreshTask = nil
            if let navigation { self.refreshNavigation = (navigation, token) }
            else { self.finishRefresh(token) }
        }
    }
    func observe(_ web: WKWebView) {
        webView = web
        let refresh = UIRefreshControl()
        refresh.isEnabled = false
        refresh.accessibilityLabel = "Reload page"
        refresh.tintColor = .clear
        refreshIndicator.frame = refresh.bounds
        refreshIndicator.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        refresh.addSubview(refreshIndicator)
        refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        refreshControl = refresh; web.scrollView.refreshControl = refresh
        // Short pages need to overscroll too. WebKit keeps its existing scroll delegate.
        web.scrollView.alwaysBounceVertical = true
        web.scrollView.panGestureRecognizer.addTarget(self, action: #selector(refreshPanChanged(_:)))
        #if DEBUG
        web.scrollView.panGestureRecognizer.addTarget(self, action: #selector(tracePan(_:)))
        traceState("attached")
        #endif
        observations = [web.observe(\.estimatedProgress, options: [.initial,.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.tab?.progress = web.estimatedProgress }
        },web.observe(\.canGoBack, options: [.initial,.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.tab?.canGoBack = web.canGoBack }
        },web.observe(\.canGoForward, options: [.initial,.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.tab?.canGoForward = web.canGoForward }
        },web.observe(\.isLoading, options: [.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { if !web.isLoading { self?.cancelRefresh() } }
        },web.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateRefreshAppearance(); self?.updateScrollChrome() }
        }]
    }
    @objc private func refreshPanChanged(_ gesture: UIPanGestureRecognizer) {
        guard let scroll = webView?.scrollView, isSurfaceVisible else { return }
        if gesture.state == .began {
            scrollChrome.beginGesture()
            pullBaselineInsetTop = scroll.adjustedContentInset.top; pullGestureActive = true
            refreshIndicator.beginPull()
        } else if gesture.state == .ended || gesture.state == .cancelled {
            pullGestureActive = false
            if gesture.state == .cancelled && refreshControl?.isRefreshing != true { refreshIndicator.finish() }
        }
        updateRefreshAppearance()
        updateScrollChrome()
    }
    private func updateRefreshAppearance() {
        guard isSurfaceVisible, let scroll = webView?.scrollView, let refresh = refreshControl, !refresh.isRefreshing else { return }
        let top = pullBaselineInsetTop ?? scroll.adjustedContentInset.top
        let distance = max(0, -scroll.contentOffset.y - top)
        // Only the ring's presentation uses this distance. UIKit owns its actual activation threshold.
        refreshIndicator.updatePull(distance: distance, threshold: max(100, refresh.bounds.height * 1.5), isDragging: pullGestureActive)
        if distance == 0 && !pullGestureActive { pullBaselineInsetTop = nil }
    }
    #if DEBUG
    private func traceState(_ event: String) {
        let scroll = webView?.scrollView
        PhoneRefreshTrace.event("\(event) surface=\(isSurfaceVisible) enabled=\(refreshControl?.isEnabled == true) refreshing=\(refreshControl?.isRefreshing == true) attached=\(scroll?.refreshControl === refreshControl) webWindow=\(webView?.window != nil) controlWindow=\(refreshControl?.window != nil) hidden=\(refreshControl?.isHidden == true) scrolling=\(scroll?.isScrollEnabled == true) bounce=\(scroll?.bounces == true) alwaysBounce=\(scroll?.alwaysBounceVertical == true)")
    }
    @objc private func tracePan(_ gesture: UIPanGestureRecognizer) {
        guard let scroll = webView?.scrollView else { return }
        if gesture.state == .began { tracedOverscroll = false; traceState("panBegan") }
        let pulledPastTop = scroll.contentOffset.y < -scroll.adjustedContentInset.top - 60
        if gesture.state == .changed && pulledPastTop && !tracedOverscroll {
            tracedOverscroll = true; traceState("pulledPastTop")
        }
        if gesture.state == .ended || gesture.state == .cancelled {
            let atTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
            PhoneRefreshTrace.event("panEnded atTop=\(atTop) pulledPastTop=\(tracedOverscroll) cancelled=\(gesture.state == .cancelled)")
            traceState("panEndedState")
        }
    }
    #endif
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        resetScrollChrome()
        if let refreshing = refreshNavigation {
            if refreshing.navigation !== navigation { cancelRefresh() }
        }
        if let tab { browser?.navigationStarted(tab, web: webView) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishRefresh(navigation: navigation); if let tab { browser?.navigationFinished(tab, web: webView) } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishRefresh(navigation: navigation); if let tab { browser?.navigationFailed(tab, web: webView, error: error) } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishRefresh(navigation: navigation); if let tab { browser?.navigationFailed(tab, web: webView, error: error) } }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        cancelRefresh()
        guard let tab, browser?.owns(tab, web: webView) == true else { return }
        tab.error = "This page was stopped by iOS. Reload to continue."; tab.isLoading = false
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let tab, browser?.owns(tab, web: webView) == true,
              let url = action.request.url, ["http", "https", "about"].contains(url.scheme?.lowercased() ?? "") else { decisionHandler(.cancel, preferences); return }
        if action.targetFrame?.isMainFrame == true {
            tab.lastNavigationWasSafeGET = (action.request.httpMethod ?? "GET") == "GET"
            preferences.preferredContentMode = tab.requestsDesktopSite ? .desktop : .mobile
        }
        decisionHandler(.allow, preferences)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let tab { browser?.openPopup(from: tab, web: webView, request: action.request) }
        return nil
    }
}
