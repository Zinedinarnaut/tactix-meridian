import SwiftUI

/// Keep tab layout preferences intact while Canvas is open. Compact page
/// chats use the page's space to preserve a usable editor width.
struct CanvasWindowLayout {
    static let minimumWidth: CGFloat = 350
    let showsPanel: Bool
    let showsCanvas: Bool
    let panelWidth: CGFloat
    let deckWidth: CGFloat
    let collapseDeck: Bool
    let canvasAvailable: CGFloat

    init(width: CGFloat, dotTab: Bool, panelOpen: Bool, canvasOpen: Bool, split: Bool) {
        showsPanel = panelOpen && !dotTab
        showsCanvas = canvasOpen && (dotTab || showsPanel)
        panelWidth = min(410, max(330, width * 0.275))
        deckWidth = max(0, width - (showsPanel ? panelWidth + 0.5 : 0))
        let minimumDeck: CGFloat = split ? 428 : (dotTab ? 368 : 320)
        collapseDeck = showsCanvas && showsPanel && deckWidth < minimumDeck + Self.minimumWidth
        canvasAvailable = collapseDeck ? deckWidth : max(Self.minimumWidth, deckWidth - minimumDeck)
    }
}

struct BrowserRootView: View {
    @StateObject private var windowOwner: BrowserWindowStoreOwner
    private var store: BrowserStore { windowOwner.store }
    @StateObject private var assistantOwner: WindowAssistantOwner
    private var assistant: AssistantStore { assistantOwner.store }
    @Binding private var externalLinks: [URL]
    @Binding private var initialSettings: SettingsCategory?
    @Binding private var opensDot: Bool?
    let resources: BrowserProfileResources
    @AppStorage("appearance") private var appearance = "light"
    @AppStorage("Atlas.tabs.vertical") private var verticalTabs = false
    init(resources: BrowserProfileResources, isPrivate: Bool = false, externalLinks: Binding<[URL]>,
         initialSettings: Binding<SettingsCategory?> = .constant(nil), opensDot: Binding<Bool?> = .constant(nil)) {
        self.resources = resources
        _externalLinks = externalLinks
        _initialSettings = initialSettings
        _opensDot = opensDot
        let profile = resources.profile
        let defaults = profile.defaults
        _assistantOwner = StateObject(wrappedValue: WindowAssistantOwner(defaults: defaults, vault: resources.vault))
        _appearance = AppStorage(wrappedValue: "light", "appearance", store: defaults)
        _verticalTabs = AppStorage(wrappedValue: false, "Atlas.tabs.vertical", store: defaults)
        // StateObject's autoclosure creates and registers a store only when this
        // window owns it. A SwiftUI value-view reconstruction cannot add a phantom window.
        _windowOwner = StateObject(wrappedValue: BrowserWindowStoreOwner(resources: resources, isPrivate: isPrivate))
    }
    var body: some View {
        @Bindable var store = windowOwner.store
        @Bindable var workspaceOwner = assistant
        GeometryReader { geometry in
            let canvas = store.dotDraft.canvas
            let layout = CanvasWindowLayout(width: geometry.size.width, dotTab: store.selectedTab.internalPage == .dot,
                panelOpen: store.showAssistant, canvasOpen: !store.isPrivate && resources.vault.state == .ready && canvas.visible,
                split: store.splitActive)
            VStack(spacing: 0) {
                BrowserChrome(store: store, assistant: assistant, resources: resources, forceHorizontalTabs: layout.showsCanvas)
                if let storageMessage = resources.vault.state.message ?? store.library.storageError {
                    StorageNotice(resources: resources, message: storageMessage, locked: resources.vault.state.isLocked, store: store, assistant: assistant)
                }
                HStack(spacing: 0) {
                    if verticalTabs && !layout.showsCanvas { VerticalTabsView(store: store).frame(width: 216); Rectangle().fill(AtlasTheme.line).frame(width: 0.5) }
                    if store.showLibrary && !layout.showsCanvas {
                        LibrarySidebar(store: store, assistant: assistant, resources: resources).frame(width: 232)
                        Rectangle().fill(AtlasTheme.line).frame(width: 0.5)
                    }
                    AtlasBrowserDeck(store: store) { tab in
                        tabPage(tab)
                            .overlay(alignment: .topTrailing) {
                                if store.showFind && tab.id == store.selection { FindBar(store: store).padding(12) }
                            }
                    }
                    // Keep Chromium mounted at its pre-Canvas viewport size, but
                    // keep a hidden page out of hit testing and keyboard focus.
                    .frame(width: layout.collapseDeck ? layout.deckWidth : nil)
                    .frame(width: layout.collapseDeck ? 0 : nil)
                    .clipped()
                    .opacity(layout.collapseDeck ? 0 : 1)
                    .allowsHitTesting(!layout.collapseDeck)
                    .accessibilityHidden(layout.collapseDeck)
                    .disabled(layout.collapseDeck)
                    .onChange(of: layout.collapseDeck) { _, collapsed in
                        guard collapsed, let window = store.browserWindow, let responder = window.firstResponder,
                              store.visibleTabs.contains(where: { $0.webView === responder }) else { return }
                        window.makeFirstResponder(nil)
                    }
                    .onChange(of: store.selection) { _, _ in
                        // A new tab must be visible, including when the page
                        // chat follows its selection. Keep the draft in the library.
                        if layout.collapseDeck && resources.dot.canvases.flush() { canvas.close() }
                    }
                    if layout.showsPanel {
                        Rectangle().fill(AtlasTheme.line).frame(width: 0.5)
                        AssistantPanel(store: store, assistant: assistant).frame(width: layout.panelWidth)
                    }
                    if layout.showsCanvas {
                        CanvasHost(dot: resources.dot, assistant: assistant, presentation: canvas,
                                   available: layout.canvasAvailable, fillAvailable: layout.collapseDeck)
                    }
                }
            }.background(AtlasTheme.canvas)
                .background(WindowBridge())
                .background(BrowserTabSearchWindowAnchor(store: store))
        }.ignoresSafeArea(.container, edges: .top)
            .frame(minWidth: 860, minHeight: 620)
            .tint(store.atlasAccent)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
            .sheet(isPresented: $store.showSplitPicker) { SplitTabPicker(store: store) }
            .sheet(isPresented: $store.showTabSearch) { BrowserTabSearchPanel(store: store) }
            .modifier(DeskPresentation(store: store, resources: resources))
            .modifier(SeasonalAppearance())
            .onChange(of: store.desk.researchSection) { _, section in
                guard let section, !store.isPrivate else { return }
                store.desk.researchSection = nil
                guard !assistant.isSending else {
                    store.transientError = "Wait for the current answer to finish before opening research tools."
                    return
                }
                assistant.reloadConfiguration()
                assistant.workspaceRoute = WorkspaceRoute(section: section)
            }
            .sheet(item: $workspaceOwner.workspaceRoute) { route in
                if !store.isPrivate {
                    AtlasWorkspaceSheet(assistant: assistant, route: route, openLink: { url in
                        store.newTab(url: url.absoluteString, select: false)
                    }, returnToChat: {
                        store.cancelAgentSession()
                        store.showAssistant = true
                    }, insertInDot: { text in
                        let opened = store.askDot(text, submit: false)
                        if opened { store.dotDraft.fromCloud = true }
                        return opened
                    })
                }
            }
            // Launch Services can deliver events before the encrypted session
            // is available. Preserve the restored tab order ahead of new links.
            .onChange(of: store.library.storageAvailable ? externalLinks : [], initial: true) { _, links in
                guard !links.isEmpty else { return }
                externalLinks.removeAll()
                for url in links { store.openExternalLink(url) }
            }
            .task {
                do {
                    // Unlock already reloads this profile's library, including
                    // the encrypted session. Only the window assistant is local.
                    try await resources.unlock()
                    assistant.reloadConfiguration()
                    store.restoreEncryptedSessionIfNeeded()
                    #if ATLAS_ISOLATION_TEST
                    await IsolationFixture.run(store)
                    #endif
                } catch { /* The window keeps its storage notice and retry action. */ }
            }
            .onChange(of: resources.vault.state) { _, state in
                if state != .ready { assistant.discardReplyDrafts() }
                if state == .ready {
                    store.library.reload()
                    assistant.reloadConfiguration()
                    store.restoreEncryptedSessionIfNeeded()
                    if !store.isPrivate { resources.sync.scheduleSync(); resources.mediaSync.scheduleSync() }
                }
            }
            .onAppear { [store, assistant] in
                store.startResourceSaver()
                if !store.isPrivate { resources.sync.start(); resources.mediaSync.start() }
                assistant.browserToolHandler = { [weak store, weak assistant] name, args in
                    guard let store else { throw BrowserToolError.message("This browser window was closed.") }
                    guard let assistant, assistant.configuration.pageContextEnabled else { throw BrowserToolError.message("Page visibility is turned off in Settings.") }
                    if name == "navigate" {
                        guard let object = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any],
                              let url = object["url"] as? String,
                              assistant.configuration.allowsPageContext(for: url) else { throw BrowserToolError.message("Page visibility is disabled for this site.") }
                    } else if !assistant.configuration.allowsPageContext(for: store.selectedTab.url) {
                        throw BrowserToolError.message("Page visibility is disabled for this site.")
                    }
                    let result = try await store.executeBrowserTool(name: name, arguments: args)
                    guard assistant.configuration.pageContextEnabled, assistant.configuration.allowsPageContext(for: store.selectedTab.url) else { throw BrowserToolError.message("Page visibility changed during this action.") }
                    return result
                }
            }
            .onChange(of: store.showingSettings) { resources.clipboard.resetCaptureBaseline() }
            .onChange(of: store.selection) {
                if assistant.isSending && assistant.mode == .agent { assistant.cancel(); store.cancelAgentSession(); assistant.error = "Agent paused because you switched tabs. Return to the task tab and ask it to continue." }
                if store.writingRequest?.tabID != store.selection { store.writingRequest = nil }
            }
            .onChange(of: store.writingRequest?.id) {
                guard let request = store.writingRequest else { return }
                guard assistant.configuration.allowsPageContext(for: request.url) else {
                    store.writingRequest = nil; assistant.error = "Allow page context for this site in Settings to use writing assistance."; return
                }
                store.cancelAgentSession(); assistant.reset(); assistant.mode = .chat
                assistant.draft = WritingAssistance.prompt(for: request.kind, text: request.text)
            }
            .onDisappear { assistant.cancel(); store.closeWindow() }
            .onChange(of: resources.account.user?.id) { _, _ in
                assistant.discardReplyDrafts()
                resources.sync.accountChanged()
                resources.mediaSync.accountChanged()
            }
            .onChange(of: store.library.storageAvailable, initial: true) { _, available in
                guard available else { return }
                store.restoreEncryptedSessionIfNeeded()
                if opensDot == true { opensDot = nil; store.runDesk(.dot) }
                else if let initialSettings {
                    self.initialSettings = nil
                    store.openSettings(initialSettings)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .atlasProviderChanged)) { note in
                if note.object as? EncryptedVault === resources.vault {
                    assistant.reloadConfiguration()
                    if !store.isPrivate { resources.assistant.reloadConfiguration() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                assistant.reloadConfiguration()
                if !store.isPrivate { resources.sync.scheduleSync(); resources.mediaSync.scheduleSync() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                assistant.reloadConfiguration()
                if let window = note.object as? NSWindow, window === store.browserWindow, BrowserProfileStore.shared.selectedProfileID != resources.profileID { try? BrowserProfileStore.shared.select(resources.profileID) }
            }
            .alert("TACTIX Meridian", isPresented: Binding(get: { store.transientError != nil }, set: { if !$0 { store.transientError = nil } })) { Button("OK") { store.transientError = nil } } message: { Text(store.transientError ?? "") }
    }
    @ViewBuilder private func tabPage(_ tab: BrowserTab) -> some View {
        Group {
            if let page = tab.internalPage, page != .extensions && !store.isPrivate {
                AtlasDeskPage(page: page, store: store, resources: resources, assistant: assistant)
            } else if tab.isExtensions && !store.isPrivate {
                AtlasExtensionsPage(profileIdentifier: store.profileIdentifier)
            } else if tab.isHome { NewTabView(store: store) }
            else {
                ChromiumSurface(store: store, tab: tab).id(tab.engineGeneration)
                    .overlay(alignment: .top) {
                        if tab.isLoading { GeometryReader { g in Rectangle().fill(Color.accentColor).frame(width: g.size.width * max(0.04, tab.progress), height: 2) }.frame(height: 2) }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(store.isVisibleTab(tab.id))
        .accessibilityHidden(!store.isVisibleTab(tab.id))
    }
}

// AssistantStore loads encrypted chat archives during initialization. Defer
// that work to the mounted window, including when launch URLs redraw its root.
@MainActor private final class WindowAssistantOwner: ObservableObject {
    let store: AssistantStore
    init(defaults: UserDefaults, vault: EncryptedVault) {
        store = AssistantStore(defaults: defaults, vault: vault)
    }
}

@MainActor final class BrowserWindowStoreOwner: ObservableObject {
    let store: BrowserStore
    init(makeStore: @MainActor () -> BrowserStore) { store = makeStore() }
    convenience init(resources: BrowserProfileResources, isPrivate: Bool) {
        self.init(makeStore: {
            let profile = resources.profile
            let restore = profile.defaults.object(forKey: "restoreTabs") as? Bool ?? true
            let browser = BrowserStore(profileIdentifier: profile.engineIdentifier, isPrivate: isPrivate,
                restoreSession: restore, library: resources.library, resourceDefaults: profile.defaults)
            if !isPrivate {
                browser.dot = resources.dot
                browser.dotCloud = resources.dotCloud
            }
            return browser
        })
    }
}

private struct StorageNotice: View {
    let resources: BrowserProfileResources
    var message: String
    var locked: Bool
    var store: BrowserStore
    var assistant: AssistantStore
    @State private var unlocking = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.secondary)
            Text(message).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
            Button(unlocking || resources.vault.isUnlocking ? "Unlocking…" : locked ? "Unlock storage" : "Retry") {
                unlocking = true
                Task { @MainActor in
                    defer { unlocking = false }
                    do {
                        try await resources.vault.unlock()
                        store.library.reload()
                        assistant.reloadConfiguration()
                        store.restoreEncryptedSessionIfNeeded()
                    } catch { /* The vault preserves the failure message and all existing files. */ }
                }
            }.disabled(unlocking || resources.vault.isUnlocking).controlSize(.small)
        }.padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.primary.opacity(0.045))
            .overlay(alignment: .bottom) { AtlasTheme.line.frame(height: 0.5) }
    }
}

private struct FindBar: View {
    @Bindable var store: BrowserStore
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 7) {
            TextField("Find in page", text: $store.findText).textFieldStyle(.plain).frame(width: 170).focused($focused).onSubmit { store.find() }.onChange(of: store.findText) { store.find() }
            Text("\(store.selectedTab.activeMatch)/\(store.selectedTab.findCount)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            ChromeButton(icon: "chevron.up", label: "Previous match") { store.find(forward: false) }
            ChromeButton(icon: "chevron.down", label: "Next match") { store.find() }
            ChromeButton(icon: "xmark", label: "Close find") { store.stopFinding() }
        }.padding(7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius)).overlay(RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius).stroke(AtlasTheme.line)).shadow(color: .black.opacity(0.1), radius: 8, y: 3).fixedSize().onAppear { focused = true }.onExitCommand { store.stopFinding() }
    }
}
