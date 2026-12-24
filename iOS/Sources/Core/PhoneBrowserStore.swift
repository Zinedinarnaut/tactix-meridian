import Foundation
import Observation
import UIKit
import WebKit

@MainActor @Observable final class PhoneBrowserStore {
    /// Nil retains the original WebKit default container. New profiles use
    /// their stable registry UUID, never the legacy container.
    let profileID: UUID?
    var selection: UUID
    private(set) var isPrivate = false
    let library: PhoneLibraryStore
    @ObservationIgnored let defaults: UserDefaults
    var error: String?
    private var preferences: PhoneBrowserPreferences { PhoneBrowserPreferences(defaults: defaults) }
    var resourceSaverEnabled: Bool { preferences.resourceSaverEnabled }
    var inactiveMinutes: Int { preferences.inactiveMinutes }
    var sleepingTabCount: Int { (regularTabs + privateTabs).filter(\.isSleeping).count }
    private var regularTabs: [PhoneBrowserTab]
    private var privateTabs: [PhoneBrowserTab] = []
    @ObservationIgnored let websiteDataStores: PhoneWebsiteDataStores
    @ObservationIgnored private var didRestore = false
    @ObservationIgnored private var lastRegularSelection: UUID?
    @ObservationIgnored private var lastPrivateSelection: UUID?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var profileActive = true
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    @ObservationIgnored private weak var activeAssistant: AssistantStore?
    @ObservationIgnored private var contextGeneration = UUID()
    var tabs: [PhoneBrowserTab] { isPrivate ? privateTabs : regularTabs }
    var selectedTab: PhoneBrowserTab { tabs.first(where: { $0.id == selection }) ?? tabs[0] }
    var isProfileActive: Bool { profileActive }

    convenience init() { self.init(library: PhoneLibraryStore()) }
    init(profileID: UUID? = nil, library: PhoneLibraryStore, defaults: UserDefaults = .standard) {
        self.profileID = profileID
        self.library = library
        self.defaults = defaults
        websiteDataStores = PhoneWebsiteDataStores(profileID: profileID)
        let first = PhoneBrowserTab(); regularTabs = [first]; selection = first.id
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.cleanInactiveTabs(memoryPressure: true) }
        }
        reloadEncryptedData()
    }
    /// Switching profiles preserves live form/POST state in its own cached
    /// store. Detaching the old surfaces prevents snapshots or view reuse from
    /// showing a different profile while SwiftUI changes the visible root.
    func setProfileActive(_ value: Bool) {
        guard profileActive != value else { return }
        profileActive = value
        if !value {
            cancelAssistant(); saveScroll(selectedTab); selectedTab.lastUsed = Date(); saveSession()
            for tab in regularTabs + privateTabs { tab.bridge?.cancelRefresh(); tab.webView?.removeFromSuperview() }
        }
    }
    func reloadEncryptedData() {
        library.reload()
        guard !didRestore, library.storageAvailable else { return }
        didRestore = true
        if preferences.restoreTabs,
           let session = library.restoreSession(), !session.tabs.isEmpty {
            regularTabs = session.tabs.prefix(100).map { saved in
                let tab = PhoneBrowserTab(id: saved.id, title: saved.title, url: saved.url, isPinned: saved.isPinned)
                tab.scroll = CGPoint(x: saved.scrollX, y: saved.scrollY); tab.isSleeping = !saved.url.isEmpty
                tab.requestsDesktopSite = saved.requestsDesktopSite ?? false
                return tab
            }
            selection = regularTabs.first(where: { $0.id == session.selection })?.id ?? regularTabs[0].id
        }
    }
    func unlockSavedData() async throws { try await library.unlock(); reloadEncryptedData() }
    func setAppActive(_ value: Bool) {
        active = value
        cleanupTask?.cancel(); cleanupTask = nil
        if !value {
            for tab in regularTabs + privateTabs { tab.bridge?.cancelRefresh() }
            cancelAssistant(); saveSession(); return
        }
        cleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
                guard let self else { break }
                await self.cleanInactiveTabs()
            }
        }
    }
    func navigate(_ text: String) {
        guard let url = PhoneAddressResolver.resolve(text, provider: preferences.searchProvider) else { return }
        cancelAssistant()
        load(URLRequest(url: url))
    }
    private func load(_ request: URLRequest) {
        guard let url = request.url else { return }
        let tab = selectedTab
        tab.url = url.absoluteString; tab.title = url.host ?? "Page"; tab.error = nil; tab.interactionState = nil
        tab.lastNavigationWasSafeGET = (request.httpMethod ?? "GET") == "GET"; tab.scroll = .zero
        ensureWebView(for: tab, loadIfNeeded: false).load(request)
        saveSession()
    }
    func openPopup(from source: PhoneBrowserTab, web: WKWebView, request: URLRequest) {
        guard profileActive, owns(source, web: web), selection == source.id, isPrivateTab(source) == isPrivate,
              let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return }
        newTab(); selectedTab.requestsDesktopSite = source.requestsDesktopSite; load(request)
    }
    func newTab(url: String = "") {
        selectedTab.bridge?.cancelRefresh()
        saveScroll(selectedTab); selectedTab.lastUsed = Date()
        cancelAssistant()
        let tab = PhoneBrowserTab()
        if isPrivate { privateTabs.append(tab) } else { regularTabs.append(tab) }
        selection = tab.id
        if !url.isEmpty { navigate(url) }
        saveSession()
    }
    func select(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }), selection != id else { return }
        selectedTab.bridge?.cancelRefresh()
        saveScroll(selectedTab); selectedTab.lastUsed = Date(); cancelAssistant(); selection = id; tab.lastUsed = Date()
        saveSession()
    }
    func closeTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if selection == id { cancelAssistant() }
        releaseWebView(tab, sleeping: false)
        if isPrivate {
            privateTabs.removeAll { $0.id == id }
            if privateTabs.isEmpty { privateTabs = [PhoneBrowserTab()]; websiteDataStores.resetPrivateBrowsing() }
        } else {
            regularTabs.removeAll { $0.id == id }
            if regularTabs.isEmpty { regularTabs = [PhoneBrowserTab()] }
        }
        if selection == id { selection = tabs[0].id }
        saveSession()
    }
    func setPrivate(_ value: Bool) {
        guard value != isPrivate else { return }
        selectedTab.bridge?.cancelRefresh()
        saveScroll(selectedTab); selectedTab.lastUsed = Date(); cancelAssistant(); saveSession()
        if isPrivate { lastPrivateSelection = selection } else { lastRegularSelection = selection }
        isPrivate = value
        if value && privateTabs.isEmpty { privateTabs = [PhoneBrowserTab()] }
        let previous = value ? lastPrivateSelection : lastRegularSelection
        selection = tabs.first(where: { $0.id == previous })?.id ?? tabs[0].id
    }
    func goBack() { cancelAssistant(); selectedTab.webView?.goBack() }
    func goForward() { cancelAssistant(); selectedTab.webView?.goForward() }
    func reloadOrStop() {
        cancelAssistant()
        let tab = selectedTab
        if tab.isLoading { tab.bridge?.cancelRefresh(); tab.webView?.stopLoading(); tab.isLoading = false }
        else if let web = tab.webView { web.reload() }
        else if !tab.url.isEmpty { _ = ensureWebView(for: tab) }
    }
    /// Pulling is an accidental gesture more easily than choosing Reload. Protect
    /// submitted/edited documents, then let WebKit reload its current page natively.
    func pullToRefresh(_ tab: PhoneBrowserTab, web: WKWebView) async -> WKNavigation? {
        #if DEBUG
        PhoneRefreshTrace.event("reloadRequested profileActive=\(profileActive) appActive=\(active) owns=\(owns(tab, web: web)) selected=\(selection == tab.id) privacyMatches=\(isPrivateTab(tab) == isPrivate) home=\(tab.isHome) surface=\(tab.bridge?.isSurfaceVisible == true) window=\(web.window != nil) webLoading=\(web.isLoading) tabLoading=\(tab.isLoading)")
        #endif
        guard canPullRefresh(tab, web: web), !web.isLoading, !tab.isLoading else { return nil }
        let url = tab.url, generation = tab.navigationGeneration, privateMode = isPrivate
        guard tab.lastNavigationWasSafeGET else {
            error = "This page was submitted from a form. Use Reload when you want to refresh it."
            return nil
        }
        let flags: [String: Any]? = await withCheckedContinuation { continuation in
            web.evaluateJavaScript("window.__ctosResourceState?.()", in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value as? [String: Any])
                case .failure: continuation.resume(returning: nil)
                }
            }
        }
        #if DEBUG
        PhoneRefreshTrace.event("validationFinished current=\(canPullRefresh(tab, web: web)) privacyMatches=\(isPrivate == privateMode) documentMatches=\(tab.navigationGeneration == generation) dirty=\(flags?["dirty"] as? Bool == true) flagsAvailable=\(flags != nil) cancelled=\(Task.isCancelled)")
        #endif
        guard !Task.isCancelled, canPullRefresh(tab, web: web), isPrivate == privateMode,
              tab.url == url, tab.navigationGeneration == generation else { return nil }
        guard !web.isLoading, !tab.isLoading, tab.lastNavigationWasSafeGET else { return nil }
        // A deliberate refresh can reload PDFs, frames and other documents whose
        // resource-saving/layout state is unknown; only actual edits block the gesture.
        guard flags?["dirty"] as? Bool != true else {
            error = "This page has unsaved form changes. Use Reload when you're ready to refresh it."
            return nil
        }
        cancelAssistant(); tab.scroll = .zero; tab.interactionState = nil
        let navigation = web.reload()
        #if DEBUG
        PhoneRefreshTrace.event("reloadCommitted navigationCreated=\(navigation != nil)")
        #endif
        return navigation
    }
    private func canPullRefresh(_ tab: PhoneBrowserTab, web: WKWebView) -> Bool {
        profileActive && active && owns(tab, web: web) && selection == tab.id && isPrivateTab(tab) == isPrivate &&
            !tab.isHome && web.window != nil && tab.bridge?.isSurfaceVisible == true
    }
    func toggleBookmark() {
        guard !isPrivate, !selectedTab.isHome else { return }
        library.toggleBookmark(title: selectedTab.title, url: selectedTab.url)
    }
    func setPinned(_ pinned: Bool, tabID: UUID) { tabs.first(where: { $0.id == tabID })?.isPinned = pinned; saveSession() }

    /// A page permission applies to one document, including when its URL is
    /// reloaded while the confirmation is on screen.
    struct AssistantPage: Equatable {
        let tabID: UUID
        let documentID: UUID
        let url: String
        var host: String { URL(string: url)?.host ?? "" }
    }
    var assistantPage: AssistantPage {
        let tab = selectedTab
        return AssistantPage(tabID: tab.id, documentID: tab.navigationGeneration, url: tab.url)
    }

    func currentContext() async -> PageContext? {
        let tab = selectedTab, generation = contextGeneration, url = selectedTab.url
        guard profileActive, active, !isPrivate, library.canRead(url), let web = tab.webView else { return nil }
        let script = "(() => { const root = document.querySelector('article,main,[role=main]') || document.body; return (root?.innerText || '').slice(0,12000); })()"
        guard let text = try? await web.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient) as? String,
              !Task.isCancelled, profileActive, active, !isPrivate, generation == contextGeneration,
              owns(tab, web: web),
              selection == tab.id, tab.url == url, web.url?.absoluteString == url, library.canRead(url) else { return nil }
        return PageContext(title: tab.title, url: url, text: text)
    }
    func send(prompt: String, assistant: AssistantStore, expectedProvider: AssistantProvider, page: AssistantPage?,
              research: ResearchOptions = .init()) async {
        guard profileActive, active, !isPrivate, !Task.isCancelled, assistant.configuration.provider == expectedProvider else { return }
        if let page, page != assistantPage { return }
        cancelAssistant(); activeAssistant = assistant
        assistant.mode = .chat; assistant.browserToolHandler = nil
        let token = contextGeneration, id = selection, url = selectedTab.url
        defer { if token == contextGeneration { activeAssistant = nil } }
        let context = page != nil && assistant.configuration.allowsPageContext(for: url) ? await currentContext() : nil
        guard profileActive, active, token == contextGeneration, id == selection, !isPrivate,
              selectedTab.url == url, !Task.isCancelled, assistant.configuration.provider == expectedProvider else { return }
        if let page, expectedProvider == .groq {
            guard page == assistantPage, !selectedTab.isLoading, selectedTab.error == nil,
                  let context, !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  assistant.configuration.allowsPageContext(for: url), library.canRead(url) else {
                assistant.error = "Meridian couldn’t read this page. Try again or send without an excerpt."
                return
            }
        }
        await assistant.send(prompt: prompt, context: context, expectedProvider: expectedProvider,
                             sharePageWithGroq: expectedProvider == .groq && page != nil, research: research)
    }
    private func cancelAssistant() { contextGeneration = UUID(); activeAssistant?.cancel(); activeAssistant = nil }

    func ensureWebView(for tab: PhoneBrowserTab, loadIfNeeded: Bool = true) -> WKWebView {
        if let web = tab.webView { return web }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = isPrivateTab(tab) ? websiteDataStores.privateBrowsing : websiteDataStores.regular
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = tab.requestsDesktopSite ? .desktop : .mobile
        config.userContentController.addUserScript(WKUserScript(source: Self.resourceScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        let coordinator = PhoneWebCoordinator(browser: self, tab: tab)
        web.navigationDelegate = coordinator; web.uiDelegate = coordinator
        coordinator.observe(web)
        tab.webView = web; tab.bridge = coordinator; tab.isSleeping = false
        if loadIfNeeded, let state = tab.interactionState { web.interactionState = state; tab.interactionState = nil }
        else if loadIfNeeded, let url = URL(string: tab.url), !tab.url.isEmpty, tab.lastNavigationWasSafeGET { web.load(URLRequest(url: url)) }
        return web
    }
    func owns(_ tab: PhoneBrowserTab, web: WKWebView) -> Bool {
        tab.webView === web && (regularTabs.contains { $0 === tab } || privateTabs.contains { $0 === tab })
    }
    func navigationStarted(_ tab: PhoneBrowserTab, web: WKWebView) {
        guard owns(tab, web: web) else { return }
        if selection == tab.id { cancelAssistant() }
        tab.navigationGeneration = UUID()
        tab.isLoading = true; tab.error = nil
    }
    func navigationFinished(_ tab: PhoneBrowserTab, web: WKWebView) {
        guard owns(tab, web: web) else { return }
        tab.url = web.url?.absoluteString ?? tab.url; tab.title = web.title ?? tab.host; tab.isLoading = false
        if !isPrivateTab(tab) { library.record(title: tab.title, url: tab.url) }
        if tab.scroll != .zero { web.scrollView.setContentOffset(tab.scroll, animated: false) }
        saveSession()
    }
    func navigationFailed(_ tab: PhoneBrowserTab, web: WKWebView, error: Error) {
        guard owns(tab, web: web) else { return }
        guard (error as NSError).code != NSURLErrorCancelled else {
            if !web.isLoading { tab.isLoading = false }
            return
        }
        tab.isLoading = false; tab.error = error.localizedDescription
    }
    func saveSession() {
        guard didRestore, library.storageAvailable else { return }
        for tab in regularTabs { saveScroll(tab) }
        library.saveSession(.init(tabs: regularTabs.map(\.saved), selection: isPrivate ? lastRegularSelection : selection))
    }
    private func saveScroll(_ tab: PhoneBrowserTab) {
        if let web = tab.webView {
            let offset = web.scrollView.contentOffset
            // The native pull control's negative overscroll is not a page position to restore.
            tab.scroll = CGPoint(x: offset.x, y: max(0, offset.y))
        }
    }
    private func isPrivateTab(_ tab: PhoneBrowserTab) -> Bool { privateTabs.contains { $0.id == tab.id } }

    func cleanInactiveTabs(memoryPressure: Bool = false) async {
        guard resourceSaverEnabled, active || memoryPressure else { return }
        for tab in regularTabs + privateTabs {
            guard let web = tab.webView, (!profileActive || tab.id != selection),
                  memoryPressure || Date().timeIntervalSince(tab.lastUsed) > Double(inactiveMinutes * 60) else { continue }
            let originalURL = tab.url
            let flags: [String: Any]? = await withCheckedContinuation { continuation in
                web.evaluateJavaScript("window.__ctosResourceState?.()", in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value): continuation.resume(returning: value as? [String: Any])
                    case .failure: continuation.resume(returning: nil)
                    }
                }
            }
            let media = await withCheckedContinuation { continuation in web.requestMediaPlaybackState { continuation.resume(returning: $0) } }
            let state = PhoneTabResourceState(isSelected: profileActive && tab.id == selection, isPrivate: isPrivateTab(tab), isPinned: tab.isPinned,
                isLoading: web.isLoading || tab.isLoading, hasMedia: (flags?["media"] as? Bool ?? true) || (media != .none && media != .paused && media != .suspended),
                hasCapture: web.cameraCaptureState != .none || web.microphoneCaptureState != .none,
                hasDirtyForm: flags?["dirty"] as? Bool ?? true, known: flags?["known"] as? Bool == true,
                safeGET: tab.lastNavigationWasSafeGET)
            guard resourceSaverEnabled, state.canSleep, tab.webView === web, tab.url == originalURL,
                  memoryPressure || Date().timeIntervalSince(tab.lastUsed) > Double(inactiveMinutes * 60) else { continue }
            saveScroll(tab); tab.interactionState = web.interactionState
            releaseWebView(tab, sleeping: true)
        }
        saveSession()
    }
    private func releaseWebView(_ tab: PhoneBrowserTab, sleeping: Bool) {
        guard let web = tab.webView else { return }
        web.stopLoading(); web.navigationDelegate = nil; web.uiDelegate = nil; web.removeFromSuperview()
        tab.bridge?.invalidate(); tab.bridge = nil; tab.webView = nil; tab.isLoading = false; tab.isSleeping = sleeping
        if !sleeping { tab.interactionState = nil }
    }
    private static let resourceScript = """
    (()=>{let dirty=false;document.addEventListener('input',()=>dirty=true,true);document.addEventListener('change',()=>dirty=true,true);
    window.__ctosResourceState=()=>({dirty:dirty||Array.from(document.querySelectorAll('input,textarea,select')).some(e=>e.type!=='hidden'&&!!e.value&&e.value!==e.defaultValue),media:document.querySelectorAll('audio,video').length>0,known:document.querySelectorAll('iframe,frame,canvas,[contenteditable=true],[role=textbox],[role=application],dialog[open]').length===0});})();
    """
}
