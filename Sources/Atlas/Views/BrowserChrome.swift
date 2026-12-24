import SwiftUI
import AppKit

struct BrowserChrome: View {
    @Bindable var store: BrowserStore
    @GestureState private var drag: TabDrag?
    var assistant: AssistantStore
    var resources: BrowserProfileResources
    let forceHorizontalTabs: Bool
    @AppStorage("Atlas.tabs.vertical") private var verticalTabs = false
    @AppStorage("Atlas.bookmarksBar") private var bookmarksBar = false
    @Namespace private var tabSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    init(store: BrowserStore, assistant: AssistantStore, resources: BrowserProfileResources, forceHorizontalTabs: Bool = false) {
        self.store = store; self.assistant = assistant; self.resources = resources
        self.forceHorizontalTabs = forceHorizontalTabs
        let defaults = resources.profile.defaults
        _verticalTabs = AppStorage(wrappedValue: false, "Atlas.tabs.vertical", store: defaults)
        _bookmarksBar = AppStorage(wrappedValue: false, "Atlas.bookmarksBar", store: defaults)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if !verticalTabs || forceHorizontalTabs {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 2) {
                                ForEach(store.tabs) { tab in
                                    TabItem(tab: tab, store: store, selectionNamespace: tabSelection)
                                        .reorderableTab(tab, in: store, axis: .horizontal, stride: tab.isPinned ? 44 : 180, drag: $drag)
                                        .id(tab.id)
                                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                                }
                            }
                            .padding(.horizontal, 8).padding(.top, 5)
                            .animation(reduceMotion ? .easeOut(duration: 0.12) : AtlasMotion.response, value: store.tabs.map(\.id))
                            .animation(reduceMotion ? nil : AtlasMotion.response, value: store.selection)
                        }
                        .onChange(of: store.selection, initial: true) { _, id in reader.scrollTo(id) }
                    }
                    .frame(maxWidth: CGFloat(store.tabs.reduce(14) { $0 + ($1.isPinned ? 44 : 180) }), maxHeight: 44)
                    .layoutPriority(0.5)
                }
                ChromeButton(icon: "plus", label: "New tab (⌘T)") { store.newTab() }
                WindowDragRegion().frame(minWidth: 48, maxWidth: .infinity, maxHeight: .infinity)
                if store.isPrivate { Label("Private", systemImage: "eye.slash").font(.system(size: 11)).foregroundStyle(.secondary) }
                if !store.isPrivate {
                    AtlasIsland(store: store, assistant: assistant, timer: resources.focusTimer)
                    if resources.focusTimer.state != .ready {
                        Button { store.runDesk(.timer) } label: {
                            Label(resources.focusTimer.display, systemImage: "timer")
                                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                .foregroundStyle(resources.focusTimer.didFinish ? Color.red : store.atlasAccent)
                                .padding(.horizontal, 10).frame(height: 26)
                                .background(store.atlasAccent.opacity(0.10), in: Capsule())
                        }.buttonStyle(.plain).help("Focus timer")
                    }
                }
                if store.transferQueue.activeCount > 0 {
                    ChromeButton(icon: "arrow.down.circle.fill", label: "Downloads (⇧⌘J)", active: true) { store.showDownloads.toggle() }
                }
                ProfileControl(store: store, resources: resources, exportBookmarks: exportBookmarks)
                    .background {
                        // Keep the keyboard and profile-menu destinations mounted even
                        // when no transfer or timer is active in the tab strip.
                        Color.clear.popover(isPresented: $store.showDownloads, arrowEdge: .bottom) {
                            DownloadsView(store: store)
                        }
                        if !store.isPrivate {
                            Color.clear.popover(isPresented: Binding(get: { store.desk.popup != nil },
                                set: { if !$0 { store.desk.popup = nil } }), arrowEdge: .bottom) {
                                workspace
                            }
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if store.dotUnread > 0 && !store.isPrivate {
                            Circle().fill(store.atlasAccent).frame(width: 7, height: 7).padding(3).allowsHitTesting(false)
                        }
                    }
                    .layoutPriority(1)
            }
            .padding(.leading, WindowChromeMetrics.reservedLeading).padding(.trailing, 10).frame(height: WindowChromeMetrics.headerHeight)
            .background(WindowTabStripAnchor())
            .background(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: 0.5) }
            .background(SeasonalTabBackground().opacity(0.5))
            .background {
                LinearGradient(colors: [store.atlasAccent.opacity(0.10), store.atlasAccent.opacity(0.17),
                                        store.atlasAccent.opacity(0.09)], startPoint: .leading, endPoint: .trailing)
                    .background(scheme == .dark ? Color.black.opacity(0.56) : Color.white.opacity(0.84))
                    .background(.thinMaterial)
            }
            navigationBar
            if bookmarksBar && !store.isPrivate { BrowserBookmarksBar(store: store) }
            Rectangle().fill(AtlasTheme.line).frame(height: 0.5)
        }
    }
    @ViewBuilder private var workspace: some View {
        if store.desk.popup == .timer {
            VStack(spacing: 0) {
                Button { store.desk.popup = .workspace } label: {
                    Label("Workspace", systemImage: "chevron.left")
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 18).frame(height: 38)
                Divider()
                AtlasFocusTimerView(timer: resources.focusTimer)
            }.frame(width: 322)
        } else {
            WorkspaceMenu(store: store, assistant: assistant, timer: resources.focusTimer)
        }
    }

    private var navigationBar: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                HStack(spacing: 1) {
                    ChromeButton(icon: "sidebar.left", label: "Show sidebar", active: store.showLibrary) { store.showLibrary.toggle() }
                    ChromeButton(icon: "chevron.left", label: "Back (⌘[)") { store.selectedTab.webView?.goBack() }
                        .disabled(!store.selectedTab.canGoBack)
                    ChromeButton(icon: "chevron.right", label: "Forward (⌘])") { store.selectedTab.webView?.goForward() }
                        .disabled(!store.selectedTab.canGoForward)
                    ChromeButton(icon: store.selectedTab.isLoading ? "xmark" : "arrow.clockwise",
                                 label: store.selectedTab.isLoading ? "Stop loading" : "Reload (⌘R)") { store.reload() }
                        .disabled(!store.selectedTab.isWebsite)
                }.frame(width: 146, alignment: .leading)
                BrowserAddressBar(store: store, assistant: assistant)
                    .frame(maxWidth: geometry.size.width * 0.61)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 2) {
                    if store.splitActive {
                        ChromeButton(icon: "rectangle.split.2x1", label: "Exit split screen (⌥⌘S)", active: true) { store.runDesk(.split) }
                    }
                    if store.selectedTab.internalPage != .dot && (store.selectedTab.isWebsite || store.showAssistant) {
                        Button { store.showAssistant.toggle() } label: {
                            HStack(spacing: 6) {
                                if let dot = store.dot, !store.isPrivate {
                                    DotAvatar(size: 21, working: dot.isRunning || assistant.isSending,
                                              animate: dot.isRunning || assistant.isSending)
                                        .dotAppearance(dot).accessibilityHidden(true)
                                    Text("Ask " + dot.name).font(.system(size: 12.5)).lineLimit(1)
                                } else {
                                    AssistantMark(size: 18)
                                    Text("Ask Dot").font(.system(size: 12.5))
                                }
                            }
                            .foregroundStyle(store.showAssistant ? store.atlasAccent : Color.primary.opacity(0.75))
                            .padding(.horizontal, 9).frame(height: AtlasMetrics.controlHeight)
                            .background(store.showAssistant ? store.atlasAccent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Ask about this page")
                    }
                }.frame(width: 146, alignment: .trailing)
            }.frame(maxHeight: .infinity)
        }.padding(.horizontal, 8).frame(height: 44).background(AtlasTheme.canvas)
    }

    private func exportBookmarks() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "TACTIX Meridian Bookmarks.html"; panel.allowedContentTypes = [.html]
        if panel.runModal() == .OK, let url = panel.url {
            do { try store.library.exportBookmarks(to: url) } catch { store.transientError = error.localizedDescription }
        }
    }
}

private struct TabItem: View {
    var tab: BrowserTab
    var store: BrowserStore
    var selectionNamespace: Namespace.ID
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 8) {
            if tab.isPinned && tab.isMuted { muteIndicator }
            else if tab.isLoading { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 14, height: 14) }
            else if tab.isHome && !tab.isPinned {
                Image(systemName: "safari.fill").font(.system(size: 15)).foregroundStyle(.tertiary)
            } else {
                Image(systemName: tab.tabSymbol).font(.system(size: 13))
                    .foregroundStyle(store.selection == tab.id ? store.atlasAccent : .secondary)
            }
            if !tab.isPinned {
                Text(tab.title).font(.system(size: 12.5)).foregroundStyle(.primary.opacity(store.selection == tab.id ? 0.78 : 0.62)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if tab.isMuted { muteIndicator }
                Button { store.closeTab(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .medium)).frame(width: 17, height: 19).contentShape(Rectangle()) }
                    .buttonStyle(.plain).opacity(hovered || store.tabs.count > 1 ? 0.65 : 0)
                    .allowsHitTesting(hovered || store.tabs.count > 1).help("Close tab")
            }
        }.padding(.horizontal, 11).frame(width: tab.isPinned ? 42 : 178, height: 39)
            .background {
                if store.selection == tab.id {
                    if reduceMotion { selectedBackground }
                    else {
                        selectedBackground
                            .matchedGeometryEffect(id: "selected-tab", in: selectionNamespace)
                    }
                } else if hovered { UnevenRoundedRectangle(topLeadingRadius: AtlasMetrics.tabRadius, topTrailingRadius: AtlasMetrics.tabRadius).fill(Color.primary.opacity(0.04)) }
            }
            .contentShape(Rectangle()).onTapGesture { store.select(tab.id) }.onHover { hovered = $0 }
            .contextMenu {
                Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
                if tab.internalPage == nil { Button("Duplicate Tab") { store.newTab(url: tab.url) } }
                if tab.isWebsite { Button(tab.isMuted ? "Unmute tab" : "Mute tab", systemImage: tab.isMuted ? "speaker.wave.2" : "speaker.slash") { tab.toggleMute() } }
                if tab.isSleeping {
                    Button("Wake Tab") { store.wakeTab(tab.id) }
                } else {
                    Button("Put Tab to Sleep") { Task { await store.putTabToSleep(tab.id) } }
                        .disabled(!store.canPutTabToSleep(tab.id))
                }
                Button("Close Tab") { store.closeTab(tab.id) }
                Button("Close Other Tabs") { for other in store.tabs where other.id != tab.id { store.closeTab(other.id) } }
            }
            .accessibilityElement(children: .contain).accessibilityLabel(tab.title + (tab.isSleeping ? ", sleeping tab" : store.selection == tab.id ? ", selected tab" : ", tab") + (tab.isMuted ? ", muted" : ""))
            .help(tab.isSleeping ? "Sleeping tab — select to reload" : tab.title)
    }
    private var selectedBackground: some View {
        TabSurface().fill(AtlasTheme.canvas)
            .overlay(TabSurface().stroke(Color.primary.opacity(0.16), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.065), radius: 4, y: -1)
    }

    private var muteIndicator: some View {
        Button { tab.toggleMute() } label: {
            Image(systemName: "speaker.slash.fill").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14, height: 19).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Unmute tab").accessibilityLabel("Unmute tab")
    }
}

/// Open at the bottom so the tab joins the navigation bar without a seam.
private struct TabSurface: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(AtlasMetrics.tabRadius, w / 2, h / 2)
        let shoulder = min(AtlasMetrics.tabShoulder, h / 2)
        var p = Path()
        p.move(to: CGPoint(x: -shoulder, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - shoulder), control: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h - shoulder))
        p.addQuadCurve(to: CGPoint(x: w + shoulder, y: h), control: CGPoint(x: w, y: h))
        return p
    }
}
