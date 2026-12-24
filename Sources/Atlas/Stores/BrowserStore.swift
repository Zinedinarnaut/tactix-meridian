import AppKit
import Observation
import ChromiumBridge
import OSLog

@MainActor @Observable final class BrowserStore: NSObject, @preconcurrency NCChromiumViewDelegate {
    var tabs: [BrowserTab]
    var selection: UUID {
        didSet {
            guard selection != oldValue else { return }
            resourceProtectionGeneration &+= 1
            if splitPaneIDs.contains(oldValue) != splitPaneIDs.contains(selection) {
                updateSplitVisibility(previous: splitPaneIDs.contains(oldValue) ? splitPaneIDs : [])
            }
            tabs.first(where: { $0.id == oldValue })?.lastActiveAt = resourceClock()
            if let tab = tabs.first(where: { $0.id == selection }) {
                if tab.internalPage == .settings { settingsReturnID = oldValue }
                tab.lastActiveAt = resourceClock()
                tab.webView?.cancelResourceSleep()
                tab.isSleeping = false; tab.sleepingSince = nil; tab.resourceProtectionReason = nil
                if splitActive, let prior = tabs.first(where: { $0.id == oldValue })?.webView,
                   browserWindow?.firstResponder === prior, tab.webView?.window != nil {
                    tab.webView?.focusPage()
                }
            }
        }
    }
    let isPrivate: Bool
    let profileIdentifier: String
    let windowID = UUID()
    var settingsCategory: SettingsCategory = .profile
    @ObservationIgnored private var settingsReturnID: UUID?
    var showingSettings: Bool { selectedTab.internalPage == .settings }
    // Settings has its own navigation. Leave the website's side panels as the user arranged them.
    private var browsingAssistant = false
    private var browsingLibrary = false
    private var settingsAssistant = false
    private var settingsLibrary = false
    var showAssistant: Bool {
        get { showingSettings ? settingsAssistant : browsingAssistant }
        set { if showingSettings { settingsAssistant = newValue } else { browsingAssistant = newValue } }
    }
    var showLibrary: Bool {
        get { showingSettings ? settingsLibrary : browsingLibrary }
        set { if showingSettings { settingsLibrary = newValue } else { browsingLibrary = newValue } }
    }
    var librarySection: LibrarySection = .tabs
    var showFind = false
    var showSplitPicker = false
    private(set) var splitPaneIDs: [UUID] = []
    var splitActive: Bool { splitPaneIDs.contains(selection) }
    var visibleTabs: [BrowserTab] {
        splitActive ? splitPaneIDs.compactMap { id in tabs.first { $0.id == id } } : [selectedTab]
    }
    func isVisibleTab(_ id: UUID) -> Bool { id == selection || (splitActive && splitPaneIDs.contains(id)) }
    var showTabSearch = false
    let desk = AtlasDeskState()
    var dotBrowser: DotBrowserTabs { dotDraft.browser }
    @ObservationIgnored var dotDraft = DotDraft()
    func resetDotWindow() {
        dotDraft.actions.reset()
        dotBrowser.reset()
        dotDraft.stopVoice()
        dotDraft = DotDraft()
    }
    weak var dot: DotStore?
    weak var dotCloud: DotCloudStore?
    var dotUnread: Int { (dot?.unread ?? 0) + (dotCloud?.unread ?? 0) }
    var findText = ""
    var addressFocusToken = 0
    var showDownloads = false
    let transferQueue = DownloadCore()
    var downloads: [DownloadItem] {
        get { transferQueue.items }
        set { transferQueue.replace(with: newValue) }
    }
    var transientError: String?
    var activeAgentTabID: UUID? { didSet { resourceProtectionGeneration &+= 1 } }
    private(set) var activeAgentSessionID: UUID?
    var writingRequest: WritingRequest? { didSet { resourceProtectionGeneration &+= 1 } }
    var selectedTab: BrowserTab { tabs.first(where: { $0.id == selection }) ?? tabs[0] }
    let library: LibraryStore
    var searchProvider: SearchProvider { SearchProvider(rawValue: resourceDefaults.string(forKey: "searchProvider") ?? "") ?? .google }
    @ObservationIgnored private var closedTabs: [SavedTab] = []
    @ObservationIgnored fileprivate var pendingSessionRestore = false
    @ObservationIgnored let resourceDefaults: UserDefaults
    @ObservationIgnored private let resourceClock: @MainActor () -> Date
    @ObservationIgnored private let resourceEngine: ResourceSaverEngine
    @ObservationIgnored private var resourceTimer: Timer?
    @ObservationIgnored private var resourceProtectionGeneration: UInt64 = 0
    @ObservationIgnored private var resourcePassRunning = false
    @ObservationIgnored private var windowClosed = false
    @ObservationIgnored fileprivate var sessionFrozen = false
    @ObservationIgnored weak var browserWindow: NSWindow? {
        didSet {
            guard oldValue !== browserWindow else { return }
            BrowserCommandTarget.shared.move(self, from: oldValue, to: browserWindow)
        }
    }
    var sleepingTabCount: Int { tabs.filter(\.isSleeping).count }
    var tabSearchWindows: [BrowserStore] { BrowserWindows.searchableStores(for: self) }
    init(profileIdentifier: String = "", isPrivate: Bool = false, restoreSession: Bool = true, library: LibraryStore? = nil,
         resourceDefaults: UserDefaults = .standard, resourceClock: @escaping @MainActor () -> Date = { Date() },
         resourceEngine: ResourceSaverEngine? = nil) {
        self.isPrivate = isPrivate
        self.profileIdentifier = ChromiumProfileEngine.canonicalIdentifier(profileIdentifier) ?? profileIdentifier
        self.resourceDefaults = resourceDefaults; self.resourceClock = resourceClock
        self.resourceEngine = resourceEngine ?? .chromium(profileIdentifier: self.profileIdentifier)
        let library = library ?? .shared
        self.library = library
        let shouldRestore = !isPrivate && ((restoreSession && !BrowserWindows.hasWindow(for: library))
            || BrowserWindows.needsSessionRestore(library))
        pendingSessionRestore = shouldRestore && !library.storageAvailable
        if shouldRestore, let session = library.restoreSession(), !session.tabs.isEmpty {
            let restored = Self.restoredTabs(session.tabs)
            tabs = restored
            selection = session.selection.flatMap { id in restored.first(where: { $0.id == id })?.id } ?? restored[0].id
        } else {
            let tab = BrowserTab(); tabs = [tab]; selection = tab.id
        }
        super.init()
        if shouldRestore, let session = library.restoreSession() {
            verifyRestoration(session)
        }
        for tab in tabs { tab.lastActiveAt = resourceClock() }
        if !isPrivate {
            if shouldRestore && library.storageAvailable { BrowserWindows.didRestore(library) }
            BrowserWindows.register(self)
        }
    }
    @discardableResult func newTab(url: String = "", select: Bool = true) -> BrowserTab {
        let tab = BrowserTab(url: url, title: url.isEmpty ? "New Tab" : AddressResolver.display(url), lastActiveAt: resourceClock())
        tabs.append(tab)
        if select { selection = tab.id; showFind = false }
        saveSession(); return tab
    }
    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        if tab.internalPage == .dot { resetDotWindow() }
        if splitPaneIDs.contains(id) { removeSplitPane(id, saving: false) }
        if !isPrivate && tab.internalPage == nil { closedTabs.append(tab.saved); closedTabs = Array(closedTabs.suffix(20)) }
        disconnectDownloads(for: tab)
        tab.lifecycleRevision &+= 1; tab.webView?.delegate = nil; tab.webView?.close(); tab.webView = nil
        tabs.remove(at: index)
        if tabs.isEmpty { let fresh = BrowserTab(); tabs = [fresh]; selection = fresh.id }
        else if selection == id {
            if tab.internalPage == .settings, let settingsReturnID, tabs.contains(where: { $0.id == settingsReturnID }) {
                selection = settingsReturnID
            } else {
                selection = tabs[min(index, tabs.count - 1)].id
            }
        }
        saveSession()
    }
    func reopenClosedTab() {
        guard let saved = closedTabs.popLast() else { return }
        let tab = BrowserTab(url: saved.url, title: saved.title, isPinned: saved.isPinned)
        if tab.isPinned { tabs.insert(tab, at: tabs.prefix(while: \.isPinned).count) }
        else { tabs.append(tab) }
        selection = tab.id; saveSession()
    }
    /// Route an explicit New Tab question through the same composer as chat.
    /// Never replace an unfinished message or inherit an attachment or tool.
    @discardableResult func askDot(_ prompt: String, submit: Bool = true) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isPrivate, !windowClosed, let dot, dot.storageAvailable, !text.isEmpty else {
            transientError = "Open a regular, unlocked profile to ask Dot."
            return false
        }
        let draft = dotDraft
        guard !dot.isRunning, !dot.paused, draft.text.isEmpty, !draft.actions.active,
              !draft.visual.active, draft.attachment == nil, draft.skill == nil, draft.mcp == nil, !draft.options.active,
              draft.route == nil, !draft.fromCloud else {
            transientError = "Finish your current Dot conversation or resume Dot first. Your question is still here."
            return false
        }
        draft.text = text
        draft.pendingHomeMessage = submit && !dot.needsSetup ? UUID() : nil
        draft.focused = true
        showAssistant = false
        openInternalPage(.dot)
        return true
    }
    func openExtensions() { openInternalPage(.extensions) }
    func openWhiteboard() { openInternalPage(.whiteboard) }
    func openSettings(_ category: SettingsCategory? = nil) {
        guard !isPrivate, !windowClosed else { return }
        if !tabs.contains(where: { $0.internalPage == .settings }) {
            settingsCategory = category ?? .profile
            settingsAssistant = false
            settingsLibrary = false
        } else if let category {
            settingsCategory = category
        }
        openInternalPage(.settings)
    }

    func openInternalPage(_ page: BrowserTab.InternalPage) {
        guard !isPrivate, !windowClosed else { return }
        if let existing = tabs.first(where: { $0.internalPage == page }) { select(existing.id); return }
        let tab = BrowserTab(title: page.rawValue, lastActiveAt: resourceClock())
        tab.internalPage = page
        tabs.append(tab)
        select(tab.id)
    }

    /// Move the actual tab object, preserving the renderer, selection, and page state.
    @discardableResult func moveTab(_ id: UUID, to targetID: UUID, after: Bool) -> Bool {
        guard !windowClosed, id != targetID, let from = tabs.firstIndex(where: { $0.id == id }),
              let target = tabs.firstIndex(where: { $0.id == targetID }),
              tabs[from].isPinned == tabs[target].isPinned else { return false }
        let insertion = target + (after ? 1 : 0) - (from < target ? 1 : 0)
        guard insertion != from else { return false }
        var reordered = tabs
        let tab = reordered.remove(at: from)
        reordered.insert(tab, at: insertion)
        tabs = reordered
        saveSession()
        return true
    }
    func moveSelectedTab(by offset: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == selection }),
              offset == -1 || offset == 1, tabs.indices.contains(from + offset) else { return }
        moveTab(selection, to: tabs[from + offset].id, after: offset > 0)
    }
    func select(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        selection = id; tab.lastActiveAt = resourceClock()
        tab.webView?.cancelResourceSleep(); tab.isSleeping = false; tab.sleepingSince = nil
        showFind = false; saveSession()
    }
    func selectNext(_ offset: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == selection }) else { return }
        select(tabs[((index + offset) % tabs.count + tabs.count) % tabs.count].id)
    }
    func togglePin(_ tab: BrowserTab) {
        tab.lifecycleRevision &+= 1; tab.webView?.cancelResourceSleep()
        tab.isPinned.toggle()
        tabs = AtlasTabPlan.pinnedFirst(tabs)
        saveSession()
    }
    func navigate(_ input: String, tab: BrowserTab? = nil) {
        // Pressing Return on a Finder document must never search for its path.
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.lowercased().hasPrefix("file:/") {
            let target = tab ?? selectedTab
            if target.url == address { retryPage(target) }
            return
        }
        guard let url = AddressResolver.resolve(input, provider: searchProvider) else { return }
        navigateToURL(url.absoluteString, tab: tab)
    }
    func navigateToURL(_ url: String, tab: BrowserTab? = nil) {
        guard let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased()) else { return }
        load(url, in: tab ?? selectedTab)
    }
    // Only the system open event can bring a local HTML document into a tab.
    // Keep regular browser and assistant navigation restricted to web URLs.
    func openExternalLink(_ url: URL) {
        guard !isPrivate, url.user == nil, url.password == nil else { return }
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return }
        case "file":
            guard ["", "localhost"].contains(url.host?.lowercased() ?? ""), url.port == nil,
                  url.path.hasPrefix("/"), ["html", "htm", "xhtml", "xht"].contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        default:
            return
        }
        restoreEncryptedSessionIfNeeded()
        if tabs.count == 1, selectedTab.isHome, !selectedTab.isPinned {
            load(url.absoluteString, in: selectedTab)
        } else {
            newTab(url: url.absoluteString)
        }
    }
    private func load(_ url: String, in target: BrowserTab) {
        target.lifecycleRevision &+= 1; target.webView?.cancelResourceSleep()
        target.isSleeping = false; target.sleepingSince = nil; target.lastActiveAt = resourceClock()
        if target.internalPage == .dot { resetDotWindow() }
        target.internalPage = nil
        if target.engineConnection == .interrupted { target.engineConnection = .restarting }
        target.url = url; target.error = nil
        target.title = AddressResolver.display(url)
        if let view = target.webView { view.loadURL(url) }
        saveSession()
    }
    func home() {
        let target = selectedTab
        if splitActive { endSplit() }
        disconnectDownloads(for: target)
        target.lifecycleRevision &+= 1; target.webView?.delegate = nil; target.webView?.close(); target.webView = nil
        target.isSleeping = false; target.sleepingSince = nil; target.engineGeneration = UUID()
        if target.internalPage == .dot { resetDotWindow() }
        target.internalPage = nil
        target.engineConnection = .connected
        target.url = ""; target.title = "New Tab"; target.error = nil; target.isLoading = false
        saveSession()
    }
    func engine(for tab: BrowserTab) -> NCChromiumView {
        if let view = tab.webView { return view }
        tab.isSleeping = false; tab.sleepingSince = nil
        let view = resourceEngine.makeView(isPrivate)
        view.zoomLevel = tab.zoomBeforeSleep
        view.audioMuted = tab.isMuted
        view.delegate = self; tab.webView = view
        if !tab.url.isEmpty { view.loadURL(tab.url) }
        return view
    }
    func closeAllViews() {
        showSplitPicker = false
        splitPaneIDs = []
        resourceProtectionGeneration &+= 1
        for tab in tabs { tab.lifecycleRevision &+= 1; tab.webView?.delegate = nil; tab.webView?.close(); tab.webView = nil }
        cancelAgentSession()
    }
    @discardableResult func beginAgentSession() -> UUID {
        let token = UUID(); activeAgentSessionID = token; activeAgentTabID = selection; return token
    }
    func endAgentSession(_ token: UUID) {
        guard activeAgentSessionID == token else { return }
        cancelAgentSession()
    }
    func cancelAgentSession() { activeAgentSessionID = nil; activeAgentTabID = nil }
    func closeWindow() {
        guard !windowClosed else { return }
        windowClosed = true; browserWindow = nil; stopResourceSaver()
        resetDotWindow()
        if !isPrivate { BrowserWindows.close(self) }
        closeAllViews()
    }
    func retryPage() { retryPage(selectedTab) }
    func retryPage(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0 === tab }), isVisibleTab(tab.id) else { return }
        guard tab.engineConnection != .restarting else { return }
        if tab.engineConnection == .interrupted { tab.engineConnection = .restarting }
        tab.error = nil
        tab.webView?.reload()
    }
    func reload() {
        if selectedTab.isLoading { selectedTab.webView?.stop() } else { retryPage() }
    }
    func find(forward: Bool = true) { selectedTab.webView?.find(findText, forward: forward) }
    func stopFinding() { showFind = false; findText = ""; selectedTab.webView?.stopFinding() }
    func insertWriting(_ text: String) {
        guard let request = writingRequest, request.editable, request.tabID == selection,
              request.url == selectedTab.url, let view = selectedTab.webView else {
            transientError = "Return to the original page and select the text again before inserting."; return
        }
        view.replaceSelection(text); view.focusPage(); writingRequest = nil
    }
    func toggleBookmark() {
        guard !isPrivate, selectedTab.isWebsite else { return }
        let tab = selectedTab; library.toggleBookmark(title: tab.title, url: tab.url)
    }
    func saveSession() {
        guard !isPrivate, !windowClosed, !sessionFrozen else { return }
        restoreEncryptedSessionIfNeeded()
        BrowserWindows.save(active: self)
    }
    @discardableResult static func prepareSessionsForQuit(in library: LibraryStore) -> Bool {
        BrowserWindows.prepareForQuit(in: library)
    }
    static func cancelSessionsQuit(in library: LibraryStore) { BrowserWindows.cancelQuit(in: library) }
    static func hasLiveSession(in library: LibraryStore) -> Bool {
        BrowserWindows.hasRestoredWindow(for: library)
    }
    /// A locked vault must not turn an unrestored session into a saved empty window.
    func restoreEncryptedSessionIfNeeded() {
        guard pendingSessionRestore, library.storageAvailable else { return }
        pendingSessionRestore = false
        BrowserWindows.didRestore(library)
        guard let session = library.restoreSession(), !session.tabs.isEmpty else { return }
        let restored = Self.restoredTabs(session.tabs.filter { saved in !tabs.contains(where: { $0.id == saved.id }) })
        if tabs.count == 1 && selectedTab.isHome {
            tabs = restored.isEmpty ? tabs : restored
            selection = session.selection.flatMap { id in tabs.first(where: { $0.id == id })?.id } ?? tabs[0].id
        } else { tabs.append(contentsOf: restored) }
        verifyRestoration(session)
    }
    // An explicit local upgrade check can verify restoration without exporting
    // a single tab title, address, profile identifier or decrypted record.
    private func verifyRestoration(_ session: BrowserSession) {
        guard !isPrivate, !session.tabs.isEmpty,
              CommandLine.arguments.contains("--verify-restoration") else { return }
        let sameTabs = tabs.elementsEqual(session.tabs) { current, saved in
            current.id == saved.id && current.url == saved.url &&
                current.title == saved.title && current.isPinned == saved.isPinned
        }
        let verified = sameTabs && (session.selection == nil || session.selection == selection)
        let log = Logger(subsystem: "com.ziz.native-atlas", category: "SessionRestore")
        log.notice("Restored tabs=\(self.tabs.count, privacy: .public) saved=\(session.tabs.count, privacy: .public) exact=\(verified, privacy: .public)")
    }
    private static func restoredTabs(_ saved: [SavedTab]) -> [BrowserTab] {
        var seen = Set<UUID>()
        return saved.map { item in
            let id = seen.insert(item.id).inserted ? item.id : UUID()
            return BrowserTab(id: id, url: item.url, title: item.title, isPinned: item.isPinned)
        }
    }
    func startResourceSaver() {
        guard !isPrivate, !windowClosed, resourceTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkResourceSaver() }
        }
        resourceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func stopResourceSaver() {
        resourceTimer?.invalidate(); resourceTimer = nil
        resourceProtectionGeneration &+= 1
        for tab in tabs { tab.webView?.cancelResourceSleep() }
    }
    func canPutTabToSleep(_ id: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }) else { return false }
        return sleepProtection(tab, checking: true) == nil
    }
    @discardableResult
    func putTabToSleep(_ id: UUID) async -> Bool {
        await putTabToSleep(.init(id: id, slot: nil), automatic: false)
    }
    func wakeTab(_ id: UUID) { select(id) }
    func checkResourceSaver() async {
        guard !windowClosed, !isPrivate, !resourcePassRunning, ResourceSaverPreferences.isEnabled(in: resourceDefaults) else { return }
        resourcePassRunning = true
        defer { resourcePassRunning = false }
        // Use one clock and preference snapshot per pass. Both are still
        // checked live after inspection and in the native close guard.
        let candidates = AtlasTabPlan.inactive(tabs, now: resourceClock(),
            interval: ResourceSaverPreferences.inactivityInterval(in: resourceDefaults))
        for candidate in candidates {
            if windowClosed || Task.isCancelled || !ResourceSaverPreferences.isEnabled(in: resourceDefaults) { break }
            _ = await putTabToSleep(candidate, automatic: true)
        }
    }
    private func sleepProtection(_ tab: BrowserTab, checking: Bool) -> String? {
        if windowClosed { return "This window is closed." }
        if isPrivate { return "Private tabs stay awake until you close them." }
        if tab.id == selection { return "The selected tab stays awake." }
        if isVisibleTab(tab.id) { return "Visible split panes stay awake." }
        if tab.isPinned { return "Pinned tabs stay awake." }
        if tab.isExtensions { return "Extensions stay available while you manage them." }
        if let page = tab.internalPage { return "\(page.rawValue) has no browser process to release." }
        if tab.isHome { return "New tabs do not have a browser process to release." }
        if tab.isSleeping { return "This tab is already asleep." }
        if checking && tab.isCheckingSleep { return "This tab's activity is being checked." }
        if tab.isLoading { return "This tab is still loading." }
        if activeAgentTabID == tab.id || writingRequest?.tabID == tab.id { return "The assistant is using this tab." }
        if transferQueue.protects(tab.id) { return "A download is in progress." }
        guard let view = tab.webView, view.browserReady, !view.isLoading else { return "The page is not ready to sleep." }
        return nil
    }
    private func putTabToSleep(_ candidate: AtlasTabPlan.Candidate, automatic: Bool) async -> Bool {
        guard let tab = candidate.resolve(in: tabs) else { return false }
        let id = candidate.id
        func refused(_ reason: String) -> Bool {
            tab.resourceProtectionReason = reason
            if !automatic { transientError = reason }
            return false
        }
        if let reason = sleepProtection(tab, checking: true) { return refused(reason) }
        guard let view = tab.webView else { return false }
        let generation = resourceProtectionGeneration
        let revision = tab.lifecycleRevision
        let url = tab.url
        tab.isCheckingSleep = true
        defer { tab.isCheckingSleep = false }
        let snapshot = await resourceEngine.inspect(view)
        guard !windowClosed, tabs.contains(where: { $0 === tab }), tab.webView === view else { return false }
        guard !Task.isCancelled, tab.lifecycleRevision == revision, resourceProtectionGeneration == generation, tab.url == url,
              view.pageURL == url, snapshot.url == url else { return refused("The tab changed while its activity was being checked.") }
        if let reason = sleepProtection(tab, checking: false) { return refused(reason) }
        if let reason = snapshot.protectionReason { return refused(reason) }
        if automatic && (!ResourceSaverPreferences.isEnabled(in: resourceDefaults)
            || resourceClock().timeIntervalSince(tab.lastActiveAt) < ResourceSaverPreferences.inactivityInterval(in: resourceDefaults)) { return false }
        // The native bridge rechecks activity and uses a non-forced close. A
        // beforeunload refusal keeps this exact view alive and attached.
        let zoomLevel = view.zoomLevel
        let closed = await resourceEngine.close(view, snapshot.token) { [weak self, weak tab, weak view] in
            guard let self, let tab, let view, !Task.isCancelled, !self.windowClosed,
                  self.tabs.contains(where: { $0 === tab }), tab.webView === view,
                  tab.lifecycleRevision == revision, self.resourceProtectionGeneration == generation,
                  tab.url == url, view.pageURL == url, self.sleepProtection(tab, checking: false) == nil else { return false }
            return !automatic || ResourceSaverPreferences.isEnabled(in: self.resourceDefaults)
                && self.resourceClock().timeIntervalSince(tab.lastActiveAt) >= ResourceSaverPreferences.inactivityInterval(in: self.resourceDefaults)
        }
        guard !windowClosed, tabs.contains(where: { $0 === tab }), tab.webView === view else { return false }
        guard closed else { return refused("This page needs to stay awake to preserve its activity.") }
        view.delegate = nil; view.removeFromSuperview(); tab.webView = nil
        tab.zoomBeforeSleep = zoomLevel
        tab.lifecycleRevision &+= 1; tab.engineGeneration = UUID()
        tab.isLoading = false; tab.canGoBack = false; tab.canGoForward = false; tab.progress = 0
        tab.resourceProtectionReason = nil
        // A tab may be selected or added to a split after Chromium begins
        // closing. Recreate any visible surface immediately in that case.
        tab.isSleeping = !isVisibleTab(id)
        tab.sleepingSince = tab.isSleeping ? resourceClock() : nil
        if !tab.isSleeping { tab.lastActiveAt = resourceClock() }
        return true
    }
    /// No tab activation or capture of browser chrome. Check the original
    /// selection even across a temporary switch away and back during XPC.
    func currentVisual(assistant: AssistantStore) async -> Data? {
        guard !windowClosed, !tabs.isEmpty, DotPageConnection.allowed(self, assistant: assistant) else { return nil }
        let tab = selectedTab, address = tab.url, revision = tab.lifecycleRevision
        let generation = resourceProtectionGeneration
        guard let view = tab.webView, let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        func stillAllowed() -> Bool {
            guard !Task.isCancelled, !windowClosed, !tabs.isEmpty, selection == tab.id, selectedTab === tab,
                  tab.lifecycleRevision == revision, resourceProtectionGeneration == generation,
                  tab.webView === view, tab.url == address, view.pageURL == address,
                  !view.privateBrowsing, view.browserReady, !view.isLoading, !view.resourceSleepClosing,
                  let window = view.window, window === browserWindow, window.isVisible, !window.isMiniaturized,
                  !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return false }
            return DotPageConnection.allowed(self, assistant: assistant)
        }
        guard stillAllowed() else { return nil }
        let bytes: Data? = await withCheckedContinuation { continuation in
            view.captureVisualImage { image, error in
                continuation.resume(returning: error == nil ? image : nil)
            }
        }
        guard let bytes, stillAllowed() else { return nil }
        let result = await Task.detached(priority: .userInitiated) { DotPageVisual.jpeg(bytes) }.value
        return stillAllowed() ? result : nil
    }
    func currentContext() async -> PageContext? {
        let tab = selectedTab
        guard tab.isWebsite, !isPrivate, library.canRead(tab.url), let view = tab.webView else { return nil }
        let originalURL = tab.url
        let originalID = tab.id
        let text = await withCheckedContinuation { continuation in view.getPageText { continuation.resume(returning: $0) } }
        // Page visibility may have changed while Chromium was reading.
        guard selection == originalID, tab.webView === view, tab.url == originalURL,
              view.pageURL == originalURL, library.canRead(originalURL) else { return nil }
        return PageContext(title: tab.title, url: originalURL, text: String(text.prefix(40000)))
    }
    func executeBrowserTool(name: String, arguments: String) async throws -> String {
        guard !isPrivate else { throw BrowserToolError.message("Agent browsing is disabled in private windows.") }
        guard let activeAgentTabID, activeAgentTabID == selection else { throw BrowserToolError.message("The active task tab changed. Start the agent again from your task tab.") }
        switch name {
        case "read_page":
            guard let context = await currentContext() else { throw BrowserToolError.message("No readable page. Navigate to a website and allow page visibility.") }
            let safe = context.sanitizedForAssistant
            return "Title: \(safe.title)\nURL: \(safe.url)\n\(safe.text)"
        case "navigate":
            let data = Data(arguments.utf8)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let value = object?["url"] as? String, let url = AddressResolver.directURL(value), library.canRead(url.absoluteString) else { throw BrowserToolError.message("Navigation requires an http(s) URL with page visibility enabled.") }
            navigateToURL(url.absoluteString)
            let view = engine(for: selectedTab)
            // Wait for actual page load, without blocking AppKit's event loop.
            try await Task.sleep(for: .milliseconds(450))
            for _ in 0..<80 {
                try Task.checkCancellation()
                if view.browserReady && !view.isLoading { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            guard view.browserReady, !view.isLoading, selection == activeAgentTabID, selectedTab.webView === view,
                  selectedTab.error == nil else { throw BrowserToolError.message(selectedTab.error ?? "The page did not finish loading. Try the task again.") }
            let safe = PageContext(title: selectedTab.title, url: selectedTab.url, text: "").sanitizedForAssistant
            return "Opened \(safe.url). \(safe.title)"
        case "list_links":
            guard library.canRead(selectedTab.url), let view = selectedTab.webView else { throw BrowserToolError.message("Page visibility is disabled or no page is open.") }
            let originalURL = selectedTab.url
            let value: Any? = try await withCheckedThrowingContinuation { continuation in
                view.evaluateJavaScript("JSON.stringify(Array.from(document.querySelectorAll('a[href]')).filter(a=>a.innerText.trim() && /^https?:/.test(a.href) && !new URL(a.href).username && !new URL(a.href).password).slice(0,80).map(a=>({text:a.innerText.trim().slice(0,150),url:a.href})))") { value, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: value) }
                }
            }
            guard selection == activeAgentTabID, selectedTab.url == originalURL, selectedTab.webView === view,
                  view.pageURL == originalURL, library.canRead(originalURL) else { throw BrowserToolError.message("The page or its visibility changed while reading links.") }
            return value as? String ?? "[]"
        default: throw BrowserToolError.message("Unsupported browser tool: \(name)")
        }
    }
    func chromiumViewDidPress(_ view: NCChromiumView) {
        guard splitActive, !windowClosed, let window = browserWindow, view.window === window,
              let tab = tabs.first(where: { $0.webView === view }), tab.id != selection,
              splitPaneIDs.contains(tab.id) else { return }
        select(tab.id)
    }

    func chromiumViewHostDidDisconnect(_ view: NCChromiumView) {
        guard let tab = tabs.first(where: { $0.webView === view }) else { return }
        // Keep the last address and title. An interruption must not add a
        // history entry, report a completed download or replay a submission.
        tab.lifecycleRevision &+= 1
        tab.isLoading = false
        tab.progress = 0
        tab.canGoBack = false
        tab.canGoForward = false
        disconnectDownloads(for: tab)
        if activeAgentTabID == tab.id { cancelAgentSession() }
        if writingRequest?.tabID == tab.id { writingRequest = nil }
        tab.engineConnection = .interrupted
        tab.error = "Your tabs are still open. Reload this page to reconnect. Unsaved changes may be lost."
    }

    func chromiumViewDidUpdateState(_ view: NCChromiumView) {
        guard let tab = tabs.first(where: { $0.webView === view }) else { return }
        guard !view.resourceSleepClosing else { return }
        if view.browserReady { tab.engineConnection = .connected }
        let wasLoading = tab.isLoading
        if view.isLoading && !wasLoading { tab.error = nil; tab.lifecycleRevision &+= 1 }
        if !view.pageURL.isEmpty && tab.url != view.pageURL { tab.lifecycleRevision &+= 1 }
        if !view.pageURL.isEmpty { tab.url = view.pageURL }
        if !view.pageTitle.isEmpty { tab.title = view.pageTitle }
        tab.isLoading = view.isLoading; tab.canGoBack = view.canGoBack; tab.canGoForward = view.canGoForward; tab.progress = view.estimatedProgress
        if wasLoading && !tab.isLoading {
            if !isPrivate && tabs.contains(where: { $0.id == tab.id }) { library.record(title: tab.title, url: tab.url) }
            saveSession()
        }
    }
    func chromiumView(_ view: NCChromiumView, didRequestNewTab url: String) {
        guard !view.resourceSleepClosing, tabs.contains(where: { $0.webView === view }) else { return }
        newTab(url: url)
    }
    func chromiumView(_ view: NCChromiumView, didCreatePopup popup: NCChromiumView) {
        guard !view.resourceSleepClosing, tabs.contains(where: { $0.webView === view }),
              popup.profileIdentifier == profileIdentifier, popup.privateBrowsing == isPrivate else { popup.close(); return }
        let tab = BrowserTab(url: popup.pageURL.isEmpty ? "about:blank" : popup.pageURL,
            title: "New Tab", lastActiveAt: resourceClock())
        popup.delegate = self; tab.webView = popup
        tabs.append(tab); selection = tab.id; showFind = false
        saveSession()
    }
    func chromiumViewDidClosePopup(_ popup: NCChromiumView) {
        guard let tab = tabs.first(where: { $0.webView === popup }) else { return }
        closeTab(tab.id)
    }
    func chromiumView(_ view: NCChromiumView, didFailLoad message: String) {
        guard let tab = tabs.first(where: { $0.webView === view }) else { return }
        if tab.engineConnection == .restarting { tab.engineConnection = .interrupted }
        tab.error = message
    }
    private func disconnectDownloads(for tab: BrowserTab) {
        transferQueue.disconnect(tab.id)
    }
    func chromiumView(_ view: NCChromiumView, didUpdateDownload download: [String: Any]) {
        guard let tab = tabs.first(where: { $0.webView === view }) else { return }
        tab.lifecycleRevision &+= 1
        guard let id = download["id"] as? Int else { return }
        let suggested = (download["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let path = download["path"] as? String ?? ""
        let complete = download["complete"] as? Bool ?? false
        let fileName = complete && !path.isEmpty ? (path as NSString).lastPathComponent : suggested
        let item = DownloadItem(id: id, name: fileName.isEmpty ? "Download" : fileName, path: path,
            percent: download["percent"] as? Int ?? -1, complete: complete,
            canceled: download["cancelled"] as? Bool ?? false, sourceTabID: tab.id,
            receivedBytes: download["receivedBytes"] as? Int64 ?? 0, totalBytes: download["totalBytes"] as? Int64 ?? -1,
            bytesPerSecond: download["speed"] as? Int64 ?? 0, interrupted: download["interrupted"] as? Bool ?? false,
            paused: download["paused"] as? Bool ?? false)
        transferQueue.update(item)
    }
    func chromiumView(_ view: NCChromiumView, didFindMatches count: Int, activeMatch active: Int) {
        guard let tab = tabs.first(where: { $0.webView === view }) else { return }
        tab.findCount = count; tab.activeMatch = active
    }
    func chromiumView(_ view: NCChromiumView, didRequestAssistance text: String, editable: Bool) {
        guard !view.resourceSleepClosing, let tab = tabs.first(where: { $0.webView === view }) else { return }
        guard !isPrivate, library.canRead(tab.url) else {
            transientError = "Allow page visibility for this site to use writing assistance."; return
        }
        select(tab.id)
        writingRequest = WritingRequest(tabID: tab.id, url: tab.url, text: text, editable: editable, kind: view.assistanceRequestKind)
        showAssistant = true
    }
}

/// A split is a window-local view of existing tabs. It never owns or copies a
/// renderer. Selecting an unrelated tab parks the group until a member returns.
extension BrowserStore {
    func toggleSplit() {
        guard !windowClosed else { return }
        if splitActive { endSplit() }
        else { showSplitPicker.toggle() }
    }

    @discardableResult
    func applySplitChoices(_ choices: [SplitChoice]) -> Bool {
        guard !windowClosed, (2...4).contains(choices.count), Set(choices.map(\.id)).count == choices.count,
              choices.allSatisfy({ choice in
                  choice.address != nil || tabs.contains { $0.id == choice.id && $0.isWebsite }
              }) else { return false }
        let ids = choices.map { choice in
            guard let address = choice.address else { return choice.id }
            return newTab(url: address.absoluteString, select: false).id
        }
        return setSplitPanes(ids)
    }

    @discardableResult
    func setSplitPanes(_ ids: [UUID]) -> Bool {
        guard !windowClosed, (2...4).contains(ids.count), Set(ids).count == ids.count,
              ids.allSatisfy({ id in tabs.contains { $0.id == id && $0.isWebsite } }) else { return false }
        let previous = splitActive ? splitPaneIDs : []
        splitPaneIDs = ids
        if !ids.contains(selection) { selection = ids[0] }
        updateSplitVisibility(previous: previous)
        showFind = false
        showSplitPicker = false
        saveSession()
        return true
    }

    func endSplit() {
        let previous = splitActive ? splitPaneIDs : []
        splitPaneIDs = []
        showSplitPicker = false
        updateSplitVisibility(previous: previous)
    }

    /// The pane's tab stays open. Closing the underlying tab calls this before
    /// tearing down its engine, preferring a visible neighbour for selection.
    func removeSplitPane(_ id: UUID, saving: Bool = true) {
        guard let index = splitPaneIDs.firstIndex(of: id) else { return }
        let previous = splitActive ? splitPaneIDs : []
        var remaining = splitPaneIDs
        remaining.remove(at: index)
        if selection == id {
            selection = remaining[min(index, remaining.count - 1)]
            showFind = false
        }
        splitPaneIDs = remaining.count > 1 ? remaining : []
        updateSplitVisibility(previous: previous)
        if saving { saveSession() }
    }

    private func updateSplitVisibility(previous: [UUID]) {
        resourceProtectionGeneration &+= 1
        for tab in tabs where previous.contains(tab.id) || (splitActive && splitPaneIDs.contains(tab.id)) {
            tab.lastActiveAt = resourceClock()
            if isVisibleTab(tab.id) {
                tab.webView?.cancelResourceSleep()
                tab.isSleeping = false
                tab.sleepingSince = nil
                tab.resourceProtectionReason = nil
            }
        }
    }
}

@MainActor private enum BrowserWindows {
    private final class Entry {
        weak var store: BrowserStore?
        init(_ store: BrowserStore) { self.store = store }
    }
    private static var entries: [Entry] = []
    // Keep a restore claim even if its initial window closes while Keychain is locked.
    private static var pendingLibraries: [LibraryStore] = []
    static func hasWindow(for library: LibraryStore) -> Bool {
        entries.contains { $0.store?.library === library }
    }
    static func hasRestoredWindow(for library: LibraryStore) -> Bool {
        // A second window can be opened before the first one has unlocked.
        hasWindow(for: library) && !pendingLibraries.contains { $0 === library }
    }
    // AppKit closes windows individually on quit. Capture the complete profile
    // before any close callbacks can replace it with just the surviving tabs.
    static func prepareForQuit(in library: LibraryStore) -> Bool {
        let stores = entries.compactMap(\.store).filter { $0.library === library }
        let previous = library.restoreSession()?.selection
        let active = stores.first { $0.browserWindow?.isKeyWindow == true }
            ?? stores.first { $0.selection == previous } ?? stores.first
        if let active, !save(active: active) { return false }
        for store in stores { store.sessionFrozen = true }
        return true
    }
    static func cancelQuit(in library: LibraryStore) {
        for store in entries.compactMap(\.store) where store.library === library { store.sessionFrozen = false }
    }
    static func needsSessionRestore(_ library: LibraryStore) -> Bool {
        pendingLibraries.contains { $0 === library } && !entries.contains {
            $0.store?.library === library && $0.store?.pendingSessionRestore == true
        }
    }
    static func didRestore(_ library: LibraryStore) { pendingLibraries.removeAll { $0 === library } }
    static func register(_ store: BrowserStore) {
        entries.removeAll { $0.store == nil }
        entries.append(Entry(store))
        if store.pendingSessionRestore && !pendingLibraries.contains(where: { $0 === store.library }) { pendingLibraries.append(store.library) }
    }
    static func searchableStores(for active: BrowserStore) -> [BrowserStore] {
        if active.isPrivate { return [active] }
        entries.removeAll { $0.store == nil }
        let others = entries.compactMap(\.store).filter {
            $0 !== active && !$0.isPrivate && $0.profileIdentifier == active.profileIdentifier && $0.library === active.library
        }
        return [active] + others
    }
    @discardableResult static func save(active: BrowserStore) -> Bool {
        entries.removeAll { $0.store == nil }
        let stores = entries.compactMap(\.store).filter { $0.library === active.library }
        guard stores.contains(where: { $0 === active }), !stores.contains(where: \.sessionFrozen) else { return false }
        // An unlock can reach another window's save before SwiftUI delivers its
        // storage observation. Restore every pending window before replacing disk state.
        for store in stores { store.restoreEncryptedSessionIfNeeded() }
        let tabs = stores.flatMap { $0.tabs.filter { $0.internalPage == nil }.map(\.saved) }
        let previous = active.library.restoreSession()?.selection
        let preferred = active.selectedTab.internalPage != nil ? previous : active.selection
        let selection = preferred.flatMap { id in tabs.first { $0.id == id }?.id } ?? tabs.first?.id
        return active.library.saveSession(BrowserSession(tabs: tabs, selection: selection))
    }
    static func close(_ store: BrowserStore) {
        let remaining = entries.compactMap(\.store).filter { $0.windowID != store.windowID && $0.library === store.library }
        if let active = remaining.first {
            if store.pendingSessionRestore { active.pendingSessionRestore = true }
            entries.removeAll { $0.store == nil || $0.store?.windowID == store.windowID }
            save(active: active)
        } else {
            save(active: store)
            entries.removeAll { $0.store == nil || $0.store?.windowID == store.windowID }
        }
    }
}

enum BrowserToolError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(message) = self { return message }; return nil }
}
