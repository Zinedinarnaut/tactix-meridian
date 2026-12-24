import SwiftUI

struct PhoneLibrarySheet: View {
    var browser: PhoneBrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var section = Section.bookmarks
    @State private var search = ""
    @State private var confirmClear = false
    private enum Section: String { case bookmarks = "Bookmarks", history = "History" }
    private var entries: [PhoneLibraryEntry] {
        let values = section == .bookmarks ? browser.library.bookmarks : browser.library.history
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? values : values.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PhoneChoicePicker(choices: [("Bookmarks", Section.bookmarks), ("History", .history)], selection: $section).padding(.horizontal, 20).padding(.bottom, 12)
                if browser.isPrivate {
                    ContentUnavailableView("Private Browsing", systemImage: "eye.slash", description: Text("Your saved library is outside this private space."))
                } else if !browser.library.storageAvailable {
                    ContentUnavailableView("Library locked", systemImage: "lock", description: Text(browser.library.storageError ?? "Unlock your iPhone to see saved pages."))
                } else if entries.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "No \(section.rawValue.lowercased()) yet" : "No matching pages", systemImage: section == .bookmarks ? "bookmark" : "clock", description: Text(section == .bookmarks ? "Save a page from the browser menu." : "Pages you visit appear here."))
                } else {
                    List(entries) { entry in
                        Button { browser.navigate(entry.url); dismiss() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: section == .bookmarks ? "bookmark" : "globe").foregroundStyle(.secondary).frame(width: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title).foregroundStyle(.primary).lineLimit(2)
                                    Text(entry.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    if section == .history { Text(entry.date, style: .date).font(.caption2).foregroundStyle(.tertiary) }
                                }
                            }.padding(.vertical, 4)
                        }.swipeActions { Button("Delete", role: .destructive) { remove(entry) } }
                    }.listStyle(.plain)
                }
            }.navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, prompt: "Search saved pages")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
                    if section == .history && !browser.library.history.isEmpty && !browser.isPrivate {
                        ToolbarItem(placement: .topBarLeading) { Button("Clear", role: .destructive) { confirmClear = true } }
                    }
                }
                .confirmationDialog("Clear browsing history on this iPhone?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear history", role: .destructive) { browser.library.clearHistory() }
                }
        }
    }
    private func remove(_ entry: PhoneLibraryEntry) {
        if section == .bookmarks { browser.library.removeBookmark(entry.id) }
        else { browser.library.removeHistory(entry.id) }
    }
}
