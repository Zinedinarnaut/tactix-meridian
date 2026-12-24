import SwiftUI

/// New sites stay in the picker until the user commits the whole group.
struct SplitChoice: Identifiable {
    let id: UUID
    let address: URL?

    init(tabID: UUID) {
        id = tabID
        address = nil
    }

    init?(address: String) {
        guard let url = AddressResolver.directURL(address), url.user == nil, url.password == nil else { return nil }
        id = UUID()
        self.address = url
    }
}

@MainActor struct SplitTabPicker: View {
    let store: BrowserStore
    @State private var choices: [SplitChoice]
    @State private var query = ""
    @FocusState private var focused: Bool

    init(store: BrowserStore) {
        self.store = store
        let initial = store.splitActive ? store.splitPaneIDs : (store.selectedTab.isWebsite ? [store.selection] : [])
        _choices = State(initialValue: initial.map { SplitChoice(tabID: $0) })
    }

    private var websites: [BrowserTab] { store.tabs.filter(\.isWebsite) }
    private var matches: [BrowserTab] {
        websites.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
            $0.url.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Split screen", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("\(choices.count) of 4").monospacedDigit().foregroundStyle(.secondary)
            }
            Text("Choose two to four tabs in this window, or add a web address.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(choices) { choice in
                    let name = choice.address?.host ?? websites.first { $0.id == choice.id }?.host ?? "Page"
                    Button { choices.removeAll { $0.id == choice.id } } label: {
                        HStack(spacing: 5) {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                        }.font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9).frame(height: 25)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }.buttonStyle(.plain).accessibilityLabel("Remove \(name) from split")
                }
                if choices.isEmpty { Text("No pages chosen").font(.caption).foregroundStyle(.secondary) }
            }.frame(height: 26)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search tabs or enter a web address", text: $query)
                    .textFieldStyle(.plain).focused($focused).onSubmit { addAddress() }
                Button("Add address") { addAddress() }
                    .disabled(choices.count == 4 || SplitChoice(address: query) == nil)
            }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                LazyVStack(spacing: 3) {
                    if matches.isEmpty {
                        ContentUnavailableView("No matching tabs", systemImage: "globe",
                            description: Text("Enter a site such as example.org and choose Add address."))
                            .frame(maxWidth: .infinity).padding(.top, 24)
                    }
                    ForEach(matches) { tab in websiteRow(tab) }
                }
            }.frame(height: 205)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { store.showSplitPicker = false }
                    .buttonStyle(SettingsActionButtonStyle()).keyboardShortcut(.cancelAction)
                Button(store.splitActive ? "Update split" : "Split screen") {
                    _ = store.applySplitChoices(choices)
                }.buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(choices.count < 2)
            }
        }.padding(18).frame(width: 516).background(AtlasTheme.canvas)
            .onAppear { focused = true }
            .onChange(of: websites.map(\.id)) { _, ids in
                choices.removeAll { $0.address == nil && !ids.contains($0.id) }
            }
    }

    private func addAddress() {
        guard choices.count < 4, let choice = SplitChoice(address: query) else { return }
        choices.append(choice)
        query = ""
        focused = true
    }

    private func websiteRow(_ tab: BrowserTab) -> some View {
        let selected = choices.contains { $0.id == tab.id }
        return Button {
            if selected { choices.removeAll { $0.id == tab.id } }
            else if choices.count < 4 { choices.append(SplitChoice(tabID: tab.id)) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.tabSymbol).foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tab.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(tab.url).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16)).foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }.padding(9).contentShape(Rectangle())
                .background(selected ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(!selected && choices.count >= 4)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
