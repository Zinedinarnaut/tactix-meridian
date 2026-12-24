import SwiftUI

struct PhoneAddressSuggestions: View {
    var browser: PhoneBrowserStore
    var query: String
    var open: (String) -> Void
    var find: (String) -> Void
    private var value: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCurrentAddress: Bool { value == browser.selectedTab.url }
    private var suggestions: [PhoneLibraryEntry] {
        guard !browser.isPrivate, browser.library.storageAvailable else { return [] }
        let filter = isCurrentAddress ? "" : value
        var urls = Set<String>()
        return (browser.library.bookmarks + browser.library.history).filter { entry in
            urls.insert(entry.url).inserted && (filter.isEmpty || entry.title.localizedCaseInsensitiveContains(filter) || entry.url.localizedCaseInsensitiveContains(filter))
        }.prefix(8).map { $0 }
    }
    var body: some View {
        List {
            if !value.isEmpty && !isCurrentAddress {
                Section {
                    Button { open(value) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(value).lineLimit(2).foregroundStyle(.primary)
                                Text(AddressResolver.directURL(value) == nil ? "Search the web" : "Open website").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: AddressResolver.directURL(value) == nil ? "magnifyingglass" : "globe") }
                    }
                    if !browser.selectedTab.isHome {
                        Button { find(value) } label: { Label("Find on this page", systemImage: "doc.text.magnifyingglass") }
                    }
                }
            }
            if isCurrentAddress && !browser.selectedTab.isHome {
                Section("Current page") {
                    Button { open(browser.selectedTab.url) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(browser.selectedTab.title).foregroundStyle(.primary).lineLimit(2)
                                Text(browser.selectedTab.url).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        } icon: { Image(systemName: "globe") }
                    }
                }
            }
            if !suggestions.isEmpty {
                Section(value.isEmpty || isCurrentAddress ? "Saved & recent" : "Matching pages") {
                    ForEach(suggestions) { entry in
                        Button { open(entry.url) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title).foregroundStyle(.primary).lineLimit(1)
                                    Text(entry.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            } icon: { Image(systemName: browser.library.isBookmarked(entry.url) ? "bookmark" : "clock") }
                        }
                    }
                }
            }
            if value.isEmpty && suggestions.isEmpty {
                Section {
                    Label(browser.isPrivate ? "Search privately" : "Search the web", systemImage: "magnifyingglass")
                    Text("Enter a website address or a search above.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }.listStyle(.insetGrouped).scrollDismissesKeyboard(.interactively)
            .background(PhoneTheme.grouped).accessibilityIdentifier("address-suggestions")
    }
}
