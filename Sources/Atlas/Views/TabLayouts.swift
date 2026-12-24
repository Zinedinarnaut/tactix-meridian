import SwiftUI

struct VerticalTabsView: View {
    @Bindable var store: BrowserStore
    @GestureState private var drag: TabDrag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace
    var body: some View {
        VStack(spacing: 8) {
            HStack { Text("Tabs").font(.system(size: 13, weight: .semibold)); Text(store.tabs.count.formatted()).foregroundStyle(.secondary); Spacer(); ChromeButton(icon: "plus", label: "New tab") { store.newTab() } }.padding(.horizontal, 13).padding(.top, 10)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(store.tabs) { tab in
                        HStack(spacing: 9) {
                            Button { store.select(tab.id) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: tab.tabSymbol).foregroundStyle(store.selection == tab.id ? store.atlasAccent : .secondary)
                                    Text(tab.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                }.padding(.leading, 11).frame(height: 37).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if tab.isMuted { Image(systemName: "speaker.slash.fill").foregroundStyle(.secondary) }
                            Button { store.closeTab(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 9)).frame(width: 24, height: 30) }.buttonStyle(.plain).help("Close tab")
                        }.font(.system(size: 12)).padding(.trailing, 4)
                            .background {
                                if store.selection == tab.id {
                                    if reduceMotion { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).fill(store.atlasAccent.opacity(0.12)) }
                                    else { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).fill(store.atlasAccent.opacity(0.12)).matchedGeometryEffect(id: "selection", in: selectionNamespace) }
                                }
                            }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .leading)))
                            .reorderableTab(tab, in: store, axis: .vertical, stride: 41, drag: $drag)
                            .contextMenu {
                                Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
                                if tab.internalPage == nil { Button("Duplicate Tab") { store.newTab(url: tab.url) } }
                                if tab.isWebsite { Button(tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.toggleMute() } }
                                if tab.isSleeping { Button("Wake Tab") { store.wakeTab(tab.id) } }
                                else { Button("Put Tab to Sleep") { Task { await store.putTabToSleep(tab.id) } }.disabled(!store.canPutTabToSleep(tab.id)) }
                                Button("Close Tab") { store.closeTab(tab.id) }
                            }
                    }
                }.padding(.horizontal, 8)
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : AtlasMotion.response, value: store.tabs.map(\.id))
                    .animation(reduceMotion ? nil : AtlasMotion.response, value: store.selection)
            }
        }.background(.regularMaterial)
    }
}

struct BrowserBookmarksBar: View {
    var store: BrowserStore
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                if store.library.bookmarks.isEmpty {
                    Text("Save a site with ⌘D to keep it here.").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.horizontal, 8)
                }
                ForEach(store.library.bookmarks.prefix(100)) { site in
                    Button { store.navigateToURL(site.url) } label: {
                        Label(site.title, systemImage: "globe").font(.system(size: 11)).lineLimit(1).frame(maxWidth: 150)
                            .padding(.horizontal, 9).frame(height: 25).contentShape(RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).help(site.url).contextMenu {
                        Button("Open in New Tab") { store.newTab(url: site.url) }
                        Button("Remove Bookmark", role: .destructive) { store.library.removeBookmark(site.id) }
                    }
                }
            }.padding(.horizontal, 9)
        }.frame(height: 31).background(AtlasTheme.canvas)
    }
}
