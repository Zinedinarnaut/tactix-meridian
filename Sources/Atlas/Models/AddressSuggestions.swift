import Foundation

/// Derived from this profile's existing history, never a second search log.
struct AddressSuggestion: Identifiable, Equatable {
    let id: UUID
    let title: String
    let page: URL?

    var isSearch: Bool { page == nil }
    func destination(using provider: SearchProvider) -> URL {
        // Repeat a search with today's provider, without replaying old query
        // parameters or interpreting a URL-shaped search as a website.
        page ?? provider.url(for: title)
    }
}

struct AddressSuggestions {
    private var searches: [AddressSuggestion] = []
    private var pages: [AddressSuggestion] = []

    private let searchFilter: SearchPrefilter
    private let pageFilter: SearchPrefilter

    @MainActor static func history(for store: BrowserStore) -> [LibraryEntry] {
        guard !store.isPrivate, store.library.storageAvailable else { return [] }
        return store.library.history
    }

    init(history: [LibraryEntry] = []) {
        var seenQueries = Set<String>(), seenPages = Set<String>()
        for entry in history.sorted(by: { $0.date > $1.date }) {
            guard let url = URL(string: entry.url),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { continue }
            if let query = Self.searchQuery(in: url) {
                guard seenQueries.insert(query.lowercased()).inserted else { continue }
                searches.append(AddressSuggestion(id: entry.id, title: query, page: nil))
            } else if seenPages.insert(url.absoluteString).inserted {
                let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                pages.append(AddressSuggestion(id: entry.id, title: title.isEmpty ? host : title, page: url))
            }
        }
        searchFilter = SearchPrefilter(searches) { $0.title }
        pageFilter = SearchPrefilter(pages) { $0.title + ($0.page?.absoluteString ?? "") }
    }

    private static func searchQuery(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return nil }
        switch host {
        case "www.google.com", "google.com", "www.google.com.au", "google.com.au", "www.bing.com", "bing.com", "search.brave.com":
            guard url.path == "/search" else { return nil }
        case "www.duckduckgo.com", "duckduckgo.com":
            guard url.path.isEmpty || url.path == "/" else { return nil }
        default: return nil
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Decode form spaces before percent escapes so C%2B%2B stays C++.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        guard let query = parts.queryItems?.first(where: { $0.name == "q" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !query.isEmpty, !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return query
    }

    func matches(_ query: String) -> [AddressSuggestion] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        // Every term must match, so the longest one alone is a safe filter.
        let term = terms.max { $0.utf8.count < $1.utf8.count } ?? ""
        let sites = pageFilter.firstMatches(in: pages, containing: term, limit: 7) { entry in
            terms.allSatisfy { entry.title.localizedStandardContains($0) || entry.page?.absoluteString.localizedStandardContains($0) == true }
        }
        let phrases = searchFilter.firstMatches(in: searches, containing: term, limit: 7 - min(sites.count, 2)) { entry in
            terms.allSatisfy { entry.title.localizedStandardContains($0) }
        }
        return phrases + sites.prefix(7 - phrases.count)
    }

    static func move(_ selection: UUID?, down: Bool, in rows: [AddressSuggestion]) -> UUID? {
        guard let index = rows.firstIndex(where: { $0.id == selection }) else {
            return down ? rows.first?.id : rows.last?.id
        }
        let next = index + (down ? 1 : -1)
        return rows.indices.contains(next) ? rows[next].id : nil
    }
}
