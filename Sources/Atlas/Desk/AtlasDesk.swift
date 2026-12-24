import AppKit
import SwiftUI

struct AtlasWebClip: Equatable, Sendable {
    var title: String
    var url: String
    var text: String
    var image: Data?
}

enum DeskSheet: String, Identifiable {
    case palette, clip, brainstorm
    var id: String { rawValue }
}

@MainActor @Observable final class AtlasDeskState {
    var sheet: DeskSheet?
    enum Popup { case workspace, timer }
    var popup: Popup?
    var researchSection: WorkspaceSection?
    var historyQuery = ""
    @ObservationIgnored var pending: (() -> Void)?
}

enum DeskAction: String, CaseIterable, Identifiable {
    case whiteboard = "Whiteboard", corkboard = "Corkboard", notebook = "Notebook", mindMap = "Mind Map"
    case timer = "Focus Timer", clipboard = "Clipboard History", history = "Smart History"
    case clip = "Clip webpage", split = "Split screen", palette = "Command palette"
    case brainstorm = "Brainstorm a mind map", tab = "New tab", find = "Find in page"
    case tabs = "Search tabs", bookmarks = "Bookmarks", downloads = "Downloads", sidebar = "Toggle sidebar"
    case recent = "Reopen closed tab", reload = "Reload page", extensions = "Extensions", ask = "Ask Dot"
    case dot = "Dot"
    case settings = "Settings"
    case workspace = "Workspace", compare = "Compare answers"
    case prompts = "Prompts", answers = "Saved answers", chats = "Chats"

    var researchSection: WorkspaceSection? {
        switch self {
        case .compare: .compare
        case .prompts: .prompts
        case .answers: .notebook
        case .chats: .chats
        default: nil
        }
    }

    var id: String { rawValue }
    var page: BrowserTab.InternalPage? {
        switch self {
        case .dot: .dot
        case .whiteboard: .whiteboard
        case .corkboard: .corkboard
        case .notebook: .notebook
        case .mindMap: .mindMap
        case .clipboard: .clipboard
        case .history: .smartHistory
        case .extensions: .extensions
        case .settings: .settings
        default: nil
        }
    }
    var symbol: String {
        if let page { return page.symbol }
        if let researchSection { return researchSection.icon }
        switch self {
        case .workspace: return "square.grid.2x2"
        case .timer: return "timer"
        case .clip: return "scissors"
        case .split: return "rectangle.split.2x1"
        case .brainstorm, .ask: return "sparkles"
        case .tab: return "plus"
        case .find, .tabs: return "magnifyingglass"
        case .bookmarks: return "bookmark"
        case .downloads: return "arrow.down.circle"
        case .sidebar: return "sidebar.left"
        case .recent: return "arrow.uturn.backward"
        case .reload: return "arrow.clockwise"
        default: return "command"
        }
    }
    var tint: Color {
        switch self {
        case .whiteboard, .split: .blue
        case .notebook: .indigo
        case .corkboard: .orange
        case .mindMap, .brainstorm: .purple
        case .timer: .red
        case .compare, .prompts, .chats, .answers: .indigo
        case .clipboard: .teal
        case .history: .green
        case .dot, .clip: .pink
        default: .secondary
        }
    }
    var shortcut: String {
        switch self {
        case .dot: "⇧⌥⌘D"
        case .whiteboard: "⌥⌘B"
        case .palette: "⌘K"
        case .split: "⌥⌘S"
        case .clip: "⇧⌘C"
        case .clipboard: "⌃⌘V"
        case .history: "⌥⇧⌘H"
        case .tab: "⌘T"
        case .tabs: "⇧⌘A"
        case .recent: "⇧⌘T"
        case .bookmarks: "⇧⌘B"
        case .find: "⌘F"
        case .downloads: "⇧⌘J"
        case .sidebar: "⇧⌘S"
        case .reload: "⌘R"
        case .ask: "⇧⌘L"
        case .settings: "⌘,"
        default: ""
        }
    }
    var aliases: String {
        switch self {
        case .dot: "companion assistant tasks schedules reminders research sources web search github wikipedia"
        case .workspace: "desk tools"
        case .corkboard: "pins pinboard thread photos sticky notes"
        case .whiteboard: "draw sketch ink marker"
        case .notebook: "write journal notes paper notebook"
        case .mindMap, .brainstorm: "diagram ideas branches mindmap"
        case .timer: "pomodoro break countdown"
        case .clip: "web clipping capture snip screenshot selection excerpt"
        case .clipboard: "copy paste clips"
        case .history: "recent visited search when"
        case .split: "panes dual windows compare side by side"
        case .settings: "preferences options configuration"
        default: ""
        }
    }
    func supported(isPrivate: Bool, website: Bool) -> Bool {
        if isPrivate && ![.tab,.palette,.split,.tabs,.reload,.find,.downloads].contains(self) { return false }
        if [.clip,.find,.reload].contains(self) && !website { return false }
        return true
    }
    static let create: [Self] = [.whiteboard, .corkboard, .notebook, .mindMap]
    static let intelligence: [Self] = [.dot, .compare, .answers, .prompts, .chats, .brainstorm]
    static let tools: [Self] = [.timer, .clip, .split, .clipboard, .history, .palette]
}

extension BrowserStore {
    func runDesk(_ action: DeskAction) {
        guard action.supported(isPrivate: isPrivate, website: selectedTab.isWebsite) else {
            if action == .clip && !isPrivate { transientError = "Open a webpage before clipping it." }
            return
        }
        if let section = action.researchSection { desk.researchSection = section; return }
        if action == .settings { openSettings(); return }
        if let page = action.page { openInternalPage(page); return }
        switch action {
        case .palette: desk.sheet = .palette
        case .brainstorm: desk.sheet = .brainstorm
        case .clip: desk.sheet = .clip
        case .workspace: desk.popup = .workspace
        case .timer: desk.popup = .timer
        case .split: toggleSplit()
        case .tab: newTab()
        case .recent: reopenClosedTab()
        case .tabs: showTabSearch = true
        case .downloads: showDownloads = true
        case .reload: reload()
        case .find: showFind = true
        case .bookmarks: librarySection = .bookmarks; showLibrary = true
        case .sidebar: showLibrary.toggle()
        case .ask: showAssistant = false; openInternalPage(.dot)
        default: break
        }
    }

    func openDeskLink(_ url: URL) {
        guard !isPrivate, AtlasClipSource.isWeb(url) else { return }
        newTab(url: url.absoluteString)
    }
}

@MainActor struct AtlasDeskPage: View {
    let page: BrowserTab.InternalPage
    let store: BrowserStore
    let resources: BrowserProfileResources
    let assistant: AssistantStore

    @ViewBuilder var body: some View {
        switch page {
        case .dot:
            if resources.vault.state == .ready {
                DotPage(dot: resources.dot, cloud: resources.dotCloud, store: store, assistant: assistant, notebook: resources.notebook)
            } else {
                ContentUnavailableView("Dot is locked", systemImage: "lock", description: Text("Unlock encrypted storage to continue."))
            }
        case .settings:
            @Bindable var browser = store
            AtlasSettingsView(assistant: assistant, resources: resources, category: $browser.settingsCategory, browser: store)
        case .whiteboard:
            AtlasWhiteboardView(library: resources.whiteboards, openLink: store.openDeskLink)
        case .corkboard:
            AtlasWhiteboardView(library: resources.corkboards, openLink: store.openDeskLink)
        case .mindMap:
            AtlasWhiteboardView(library: resources.mindMaps, openLink: store.openDeskLink, brainstorm: { store.runDesk(.brainstorm) })
        case .notebook:
            AtlasNotebookView(store: resources.notebook, openLink: store.openDeskLink)
        case .clipboard:
            AtlasClipboardView(clipboard: resources.clipboard)
        case .smartHistory:
            SmartHistoryView(store: store, didRemove: { entry in
                assistant.reloadConfiguration()
                for memory in assistant.memories where memory.url == entry.url {
                    assistant.forgetMemory(memory.id)
                }
            })
        case .extensions:
            EmptyView()
        }
    }
}

@MainActor struct DeskPresentation: ViewModifier {
    let store: BrowserStore
    let resources: BrowserProfileResources
    func body(content: Content) -> some View {
        @Bindable var desk = store.desk
        content
            .onChange(of: resources.vault.state, initial: true) { _, state in
                guard !store.isPrivate else { return }
                if state == .ready {
                    resources.clipboard.start(library: store.library)
                    resources.dot.start(assistant: resources.assistant)
                    resources.dotCloud.start()
                } else {
                    resources.dot.stop()
                    resources.dotCloud.stop()
                    store.resetDotWindow()
                }
            }
            .onChange(of: resources.account.state) {
                if !store.isPrivate && resources.vault.state == .ready { resources.dotCloud.accountChanged() }
            }
            .onChange(of: resources.account.user?.id) {
                if !store.isPrivate && resources.vault.state == .ready { resources.dotCloud.accountChanged() }
            }
            .sheet(item: $desk.sheet, onDismiss: {
                let run = desk.pending
                desk.pending = nil
                if let run { DispatchQueue.main.async { run() } }
            }) { page in
                switch page {
                case .palette: AtlasCommandPalette(store: store)
                case .clip: if !store.isPrivate { WebClipPanel(store: store, resources: resources) }
                case .brainstorm: if !store.isPrivate { MapBrainstormPanel(store: store, library: resources.mindMaps) }
                }
            }
    }
}
