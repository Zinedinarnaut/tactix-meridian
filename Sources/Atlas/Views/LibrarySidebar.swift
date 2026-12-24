import SwiftUI

struct LibrarySidebar: View {
    @Bindable var store: BrowserStore
    @GestureState private var drag: TabDrag?
    var assistant: AssistantStore
    var resources: BrowserProfileResources
    private var account: CTOSAccountStore { resources.account }
    @State private var query = ""
    @State private var syncedTabs = false
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("TACTIX Meridian").font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                ChromeButton(icon: "square.and.pencil", label: "New chat") {
                    assistant.reset(); store.cancelAgentSession(); store.home()
                }
            }.padding(.horizontal, 15).padding(.vertical, 12)
            SidebarSearchField(text: $query).padding(.horizontal, 13).padding(.bottom, 13)
            HStack(spacing: 0) {
                ForEach(LibrarySection.allCases) { section in
                    Button { store.librarySection = section } label: {
                        Image(systemName: section.icon).font(.system(size: AtlasMetrics.iconSize)).foregroundStyle(store.librarySection == section ? Color.accentColor : .secondary).frame(maxWidth: .infinity).frame(height: AtlasMetrics.controlHeight).background(store.librarySection == section ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                    }.buttonStyle(.plain).help(section.rawValue)
                }
            }.padding(.horizontal, 13).padding(.bottom, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    Text(store.librarySection.rawValue).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 5)
                    if store.librarySection == .tabs {
                        if !store.isPrivate {
                            Button { syncedTabs = true } label: { Label("Tabs from other devices", systemImage: "rectangle.on.rectangle").font(.system(size: 12)).padding(10) }.buttonStyle(.plain)
                        }
                        let visibleTabs = store.tabs.filter { matches($0.title + $0.url) }
                        ForEach(visibleTabs) { tab in
                            Button { store.select(tab.id) } label: {
                                HStack(spacing: 9) { Image(systemName: tab.tabSymbol).foregroundStyle(.secondary); Text(tab.title).lineLimit(1); Spacer(minLength: 0) }.font(.system(size: 12)).padding(.horizontal, 9).frame(height: 32).background(store.selection == tab.id ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                                .reorderableTab(tab, in: store, axis: .vertical, stride: 35, drag: $drag, visible: visibleTabs)
                        }
                        if !store.isPrivate && !assistant.conversations.isEmpty {
                            Text("Your chats").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 20).padding(.bottom, 6)
                            ForEach(WorkspaceSearch.chats(assistant.conversations, matching: query)) { conversation in
                                Button { store.cancelAgentSession(); assistant.openConversation(conversation); store.showAssistant = true } label: { Text(conversation.title).font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 32) }.buttonStyle(.plain)
                                    .contextMenu { Button("Delete Chat", role: .destructive) { assistant.deleteConversation(conversation.id) } }
                            }
                        }
                    } else {
                        if store.librarySection == .history && !store.isPrivate {
                            Button { store.desk.historyQuery = query; store.runDesk(.history) } label: {
                                Label("Smart History", systemImage: "clock.arrow.circlepath").font(.system(size: 12, weight: .medium)).padding(9)
                            }.buttonStyle(.plain)
                        }
                        let entries = store.library.sidebarSites(history: store.librarySection == .history, query: query)
                        if entries.isEmpty {
                            Text(query.isEmpty ? (store.librarySection == .history ? "Pages you visit will appear here." : "Save a page with ⌘D.") : "No matches").font(.system(size: 12)).foregroundStyle(.tertiary).padding(10)
                        }
                        ForEach(entries) { entry in
                            Button { store.navigateToURL(entry.url) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: store.librarySection == .history ? "clock" : "bookmark").font(.system(size: 12)).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) { Text(entry.title).font(.system(size: 12)).lineLimit(1); Text(entry.host).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                                    Spacer(minLength: 0)
                                }.padding(.horizontal, 9).padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).contextMenu {
                                Button("Open in New Tab") { store.newTab(url: entry.url) }
                                Button("Remove", role: .destructive) {
                                    if store.librarySection == .history {
                                        store.library.removeHistory(entry.id)
                                        for memory in assistant.memories where memory.url == entry.url { assistant.forgetMemory(memory.id) }
                                    }
                                    else { store.library.toggleBookmark(title: entry.title, url: entry.url) }
                                }
                            }
                        }
                    }
                }.padding(.horizontal, 8).padding(.bottom, 20)
            }
            Divider()
            HStack(spacing: 8) {
                Button {
                    BrowserCommandTarget.shared.presentSettings(.profile, from: store, using: openWindow)
                } label: {
                    HStack(spacing: 8) {
                        if store.isPrivate { Image(systemName: "eye.slash").font(.system(size: 20)).frame(width: AtlasMetrics.profileSize, height: AtlasMetrics.profileSize) }
                        else { ProfileAvatar(userID: account.user?.id, size: AtlasMetrics.profileSize, displayName: account.user?.title ?? resources.profile.name, store: resources.avatars) }
                        Text(store.isPrivate ? "Private window" : account.user?.title ?? "Personal browser").font(.system(size: 12.5)).lineLimit(1)
                    }
                }.buttonStyle(.plain).accessibilityLabel("View profile").disabled(store.isPrivate)
                Spacer(minLength: 0)
                ChromeButton(icon: "gearshape", label: "Settings") { BrowserCommandTarget.shared.presentSettings(from: store, using: openWindow) }
            }.foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 12)
        }.background(.regularMaterial)
            .sheet(isPresented: $syncedTabs) { SyncedTabsView(sync: resources.sync) { url in syncedTabs = false; store.newTab(url: url) } }
    }
    private func matches(_ value: String) -> Bool { query.isEmpty || value.localizedCaseInsensitiveContains(query) }
}
