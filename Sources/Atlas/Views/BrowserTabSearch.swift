import AppKit
import SwiftUI

@MainActor struct BrowserTabSearchResult: Identifiable {
    let store: BrowserStore
    let tab: BrowserTab
    let currentWindow: Bool
    nonisolated let id: String
    init(store: BrowserStore, tab: BrowserTab, currentWindow: Bool) {
        self.store = store; self.tab = tab; self.currentWindow = currentWindow
        id = store.windowID.uuidString + ":" + tab.id.uuidString
    }
}

enum BrowserTabSearchIndex {
    static func matches(title: String, url: String, query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            title.localizedStandardContains(String(term)) || url.localizedStandardContains(String(term))
        }
    }
    @MainActor static func results(for active: BrowserStore, query: String) -> [BrowserTabSearchResult] {
        active.tabSearchWindows.flatMap { store in
            store.tabs.filter { matches(title: $0.title, url: $0.url, query: query) }
                .map { BrowserTabSearchResult(store: store, tab: $0, currentWindow: store === active) }
        }
    }
    @MainActor static func activate(_ result: BrowserTabSearchResult, from active: BrowserStore) {
        guard active.tabSearchWindows.contains(where: { $0 === result.store }),
              result.store.tabs.contains(where: { $0 === result.tab }) else { return }
        result.store.select(result.tab.id)
        result.store.browserWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// Selection only: searching and switching never close, reload or rewrite tabs.
@MainActor struct BrowserTabSearchPanel: View {
    var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedID: String?
    @State private var pendingSelection: BrowserTabSearchResult?
    @FocusState private var searchFocused: Bool
    private var results: [BrowserTabSearchResult] { BrowserTabSearchIndex.results(for: store, query: query) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Search tabs").font(.system(size: 17, weight: .semibold))
                    Text(store.isPrivate ? "This private window" : "Open windows in this profile")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(SettingsActionButtonStyle()).keyboardShortcut(.cancelAction)
            }.padding(18)
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search by title or address", text: $query).textFieldStyle(.plain)
                    .font(.system(size: 13)).focused($searchFocused).onSubmit { openSelected() }
                    .accessibilityLabel("Search open tabs")
            }.padding(11).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .padding(.horizontal, 18).padding(.bottom, 12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 3) {
                    if results.isEmpty {
                        ContentUnavailableView("No matching tabs", systemImage: "magnifyingglass",
                            description: Text("Try another title or part of an address."))
                            .frame(maxWidth: .infinity).padding(.vertical, 35)
                    }
                    ForEach(results) { result in
                        Button { open(result) } label: {
                            HStack(spacing: 11) {
                                Image(systemName: result.tab.tabSymbol)
                                    .font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(result.tab.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                    Text(result.tab.isWebsite ? result.tab.url : "TACTIX Meridian").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                if result.tab.isPinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.secondary) }
                                if result.tab.isMuted { Image(systemName: "speaker.slash.fill").font(.system(size: 10)).foregroundStyle(.secondary) }
                                if !result.currentWindow { Text("Other window").font(.system(size: 10.5)).foregroundStyle(.secondary) }
                                else if result.tab.id == store.selection { Image(systemName: "checkmark").font(.system(size: 11)).foregroundStyle(.secondary) }
                            }.padding(11).contentShape(Rectangle())
                                .background(selectedID == result.id ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                        }.buttonStyle(.plain).onHover { if $0 { selectedID = result.id } }
                            .accessibilityElement(children: .combine)
                    }
                }.padding(9)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Text("\(results.count) \(results.count == 1 ? "tab" : "tabs") · Return to switch · Esc to dismiss")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 11)
        }.frame(width: 590, height: 445).background(AtlasTheme.canvas)
            .onAppear { searchFocused = true; selectedID = results.first?.id }
            .onDisappear { if let pendingSelection { BrowserTabSearchIndex.activate(pendingSelection, from: store) } }
            .onChange(of: query) { selectedID = results.first?.id }
            .onMoveCommand { direction in
                guard direction == .up || direction == .down, !results.isEmpty else { return }
                let current = results.firstIndex(where: { $0.id == selectedID }) ?? 0
                selectedID = results[min(results.count - 1, max(0, current + (direction == .down ? 1 : -1)))].id
            }
    }
    private func openSelected() {
        if let result = results.first(where: { $0.id == selectedID }) ?? results.first { open(result) }
    }
    private func open(_ result: BrowserTabSearchResult) {
        pendingSelection = result
        dismiss()
    }
}

@MainActor struct BrowserTabSearchButton: View {
    var store: BrowserStore
    var body: some View {
        ChromeButton(icon: "magnifyingglass", label: "Search tabs (⌘⇧A)") { store.showTabSearch = true }
    }
}

/// Gives cross-window tab selection a real window target, including home tabs
/// whose Chromium view has not been created or is detached while inactive.
struct BrowserTabSearchWindowAnchor: NSViewRepresentable {
    var store: BrowserStore
    func makeNSView(context: Context) -> NSView { Anchor(store: store) }
    func updateNSView(_ nsView: NSView, context: Context) { store.browserWindow = nsView.window }
    private final class Anchor: NSView {
        weak var store: BrowserStore?
        init(store: BrowserStore) { self.store = store; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); store?.browserWindow = window }
    }
}
