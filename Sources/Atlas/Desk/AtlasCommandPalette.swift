import SwiftUI

enum PaletteSearch {
    static func commands(_ text: String, isPrivate: Bool, website: Bool) -> [DeskAction] {
        let query = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = query.split(whereSeparator: \.isWhitespace)
        return DeskAction.allCases.filter { action in
            guard action != .palette, action.supported(isPrivate: isPrivate, website: website) else { return false }
            let haystack = action.rawValue.lowercased() + " " + action.aliases
            return words.allSatisfy { haystack.contains($0) }
        }.sorted { a,b in
            func priority(_ value: DeskAction) -> Int {
                let name = value.rawValue.lowercased()
                if name == query { return 0 }
                if name.hasPrefix(query) { return 1 }
                return name.contains(query) ? 2 : 3
            }
            return priority(a) < priority(b)
        }
    }
}

@MainActor struct AtlasCommandPalette: View {
    let store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool
    private struct Match: Identifiable {
        var id: String
        var title: String
        var info: String
        var symbol: String
        var tint: Color
        var run: @MainActor (BrowserStore) -> Void
    }

    private var matches: [Match] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = PaletteSearch.commands(search, isPrivate: store.isPrivate, website: store.selectedTab.isWebsite).map { action in
            Match(id: action.id, title: action == .split && store.splitActive ? "Exit split screen" : action.rawValue,
                  info: action.shortcut, symbol: action.symbol, tint: action.tint, run: { $0.runDesk(action) })
        }
        if !search.isEmpty {
            for match in BrowserTabSearchIndex.results(for: store, query: search).prefix(10) {
                results.append(Match(id: match.id, title: match.tab.title, info: "Switch tab",
                                     symbol: match.tab.tabSymbol, tint: .blue) { active in
                    BrowserTabSearchIndex.activate(match, from: active)
                })
            }
            if !store.isPrivate {
                for site in store.library.paletteBookmarks(search, limit: 5) {
                    guard let url = URL(string: site.url), AtlasClipSource.isWeb(url) else { continue }
                    results.append(Match(id: "saved-"+site.id.uuidString, title: site.title.isEmpty ? site.host : site.title,
                                         info: "Bookmark", symbol: "bookmark", tint: .orange) { $0.openDeskLink(url) })
                }
                results.append(Match(id: "query", title: "Search history for “\(search)”",
                                     info: "Smart History", symbol: "clock.arrow.circlepath", tint: .green) {
                    $0.desk.historyQuery = search
                    $0.runDesk(.history)
                })
            }
        }
        return results
    }

    var body: some View {
        let results = matches
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "command").font(.title2).foregroundStyle(.secondary)
                TextField(store.isPrivate ? "Search commands and private tabs" : "Search commands, tabs and bookmarks", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                    .onSubmit { if results.indices.contains(selected) { choose(results[selected]) } }
                    .onKeyPress(.downArrow) { move(1, count: results.count); return .handled }
                    .onKeyPress(.upArrow) { move(-1, count: results.count); return .handled }
                Button("esc") { dismiss() }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))
                    .keyboardShortcut(.cancelAction)
            }.padding(19)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if results.isEmpty {
                            ContentUnavailableView("No matches", systemImage: "magnifyingglass")
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, item in
                            Button { choose(item) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: item.symbol).font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(item.tint).frame(width: 28, height: 28)
                                        .background(item.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                    Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                    Spacer()
                                    Text(item.info).font(.system(size: 12)).foregroundStyle(.secondary)
                                    if i == selected { Image(systemName: "return").foregroundStyle(Color.accentColor) }
                                }.padding(.horizontal, 10).frame(height: 43)
                                    .background(Color.accentColor.opacity(i == selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(i).accessibilityAddTraits(i == selected ? .isSelected : [])
                                .onContinuousHover { phase in if case .active = phase { selected = i } }
                        }
                    }.padding(9)
                }.onChange(of: selected) { _, i in proxy.scrollTo(i) }
                    .onChange(of: query) { _,_ in selected = 0; proxy.scrollTo(0, anchor: .top) }
                    .onChange(of: results.count) { _, count in if selected >= count { selected = 0 } }
            }
            Divider()
            HStack(spacing: 14) {
                Text("Workspace").fontWeight(.semibold)
                Spacer()
                Text("↑ ↓  Navigate")
                Text("↩  Open")
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 19).frame(height: 37)
        }.frame(width: 566, height: 443)
            .onAppear { focused = true }
    }
    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selected = (selected + delta + count) % count
    }

    private func choose(_ match: Match) {
        store.desk.pending = { [weak store] in
            guard let store else { return }
            match.run(store)
        }
        dismiss()
    }
}
