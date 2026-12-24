import Foundation
import Testing
@testable import Atlas

@Suite("Bookmark indexes")
struct BookmarkCoreTests {
    private func sample(_ count: Int) -> [LibraryEntry] {
        let names = ["Swift compiler", "Rust guide", "Weekend travel", "Local music", "News", "Source code"]
        return (0..<count).map { n in
            let name = n % 79 == 0 ? "Café 東京" : names[n % names.count]
            return LibraryEntry(title: "\(name) #\(n)", url: "https://docs\(n % 11).example.test/guides/\(n)/index.html")
        }
    }

    private func originalPalette(_ entries: [LibraryEntry], _ query: String) -> [LibraryEntry] {
        Array(entries.lazy.filter {
            BrowserTabSearchIndex.matches(title: $0.title, url: $0.url, query: query)
        }.prefix(5))
    }

    @Test func membershipUsesExactSwiftEqualityIncludingCanonicalEquivalence() {
        var rows = sample(250)
        rows[0].url = "https://example.test/cafe\u{301}"
        rows[1].url = rows[0].url
        rows[13].url = "https://example.test/\u{212a}"
        let index = BookmarkIndex(rows)
        for url in ["", "https://example.test/café", "https://example.test/K", rows[222].url,
                    rows[222].url.uppercased(), rows[34].url + "#fragment", rows[3].url + "/"] {
            #expect(index.contains(url) == rows.contains { $0.url == url })
        }
    }

    @Test func searchMatchesPlatformWithCapsAndFallbacks() {
        for count in [0, 12, 64, 401, 8193] {
            var entries = sample(count)
            if count > 4 {
                entries[1].title = "A\0control"
                entries[2].title = "Straße and Cafe\u{301}"
                entries[3].title = "Fullwidth ＡＢＣ"
            }
            let index = BookmarkIndex(entries)
            #expect(index.sidebar("") == Array(entries.prefix(300)))
            for query in ["Swift", "docs", "HTTPS://docs5", "x", "abc", "Café", "strasse", "東京", "0https", "A\0",
                          "guides/8192/", "zzzzz", "travel docs4", "rust 31", "docs10 example.test/"] {
                let reference = Array(entries.lazy.filter { ($0.title + $0.url).localizedCaseInsensitiveContains(query) }.prefix(300))
                #expect(index.sidebar(query) == reference, "Sidebar count \(count), query \(query.debugDescription)")
                #expect(index.palette(query, limit: 5) == originalPalette(entries, query), "Palette count \(count), query \(query.debugDescription)")
            }
            #expect(index.palette("swift", limit: 0).isEmpty)
        }
    }

    @MainActor @Test func savedChangesReplaceBothIndexesWithoutCrossingProfiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bookmark-core-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func library(_ name: String, entries: [LibraryEntry]) throws -> LibraryStore {
            let base = root.appendingPathComponent(name)
            let vault = EncryptedVault(directory: base.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore())
            try vault.write(LibrarySitesRecord(bookmarks: entries, history: [], deletions: []), key: "library-sites-v1")
            return LibraryStore(directory: base, vault: vault)
        }
        var rows = sample(81)
        let old = rows[4].url
        let first = try library("one", entries: rows)
        rows[4].url = "https://different.example.test/"
        let other = try library("two", entries: rows)
        #expect(first.isBookmarked(old))
        #expect(!other.isBookmarked(old))
        #expect(first.paletteBookmarks("different", limit: 5).isEmpty)
        #expect(other.paletteBookmarks("different", limit: 5).count == 1)
        let payload = BrowserSyncPayload(title: "Synced title", url: rows[4].url)
        let change = BrowserSyncRecord(id: rows[4].id, kind: .bookmark, deviceId: UUID(), revision: 1,
                                       deleted: false, payload: payload, updatedAt: "2026-01-02T16:00:00Z")
        try first.applySyncedRecords([change])
        #expect(first.bookmarks.count == rows.count)
        #expect(!first.isBookmarked(old))
        #expect(first.isBookmarked(payload.url))
        #expect(first.paletteBookmarks("different synced", limit: 5).map(\.id) == [change.id])
        first.record(title: "Another page", url: old)
        #expect(first.sidebarSites(history: false, query: "synced").map(\.id) == [change.id])
        first.removeBookmark(change.id)
        #expect(!first.isBookmarked(payload.url))
        #expect(first.paletteBookmarks("synced", limit: 5).isEmpty)
        #expect(other.isBookmarked(payload.url))
        first.reload()
        #expect(!first.isBookmarked(payload.url))
    }

    #if ATLAS_RUST_DOT && ATLAS_RUST_SEARCH
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func benchmark() throws {
        let entries = sample(3000)
        let urls = (0..<128).map { i in
            i.isMultiple(of: 2) ? entries[(i * 2371) % entries.count].url : "https://missing.test/\(i)"
        }
        let queries = ["Rust", "music", "docs5", "#2917", "guides/27", "Compiler #819", "index.html",
                       "not-present", "travel docs4", "guides/2999/"]
        func measure<T: Equatable>(_ label: String, previous: () -> (() -> T), current: () -> (() -> T)) throws {
            func time(_ operation: () -> T) -> (Double, T) {
                let start = ContinuousClock.now
                let value = operation()
                let elapsed = start.duration(to: .now).components
                return (Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15, value)
            }
            var samples = [[Double]](repeating: [], count: 4)
            for i in 0..<13 {
                func pair(_ factory: () -> (() -> T)) -> [(Double, T)] {
                    var run: (() -> T)?
                    let cold = time {
                        let operation = factory()
                        run = operation
                        return operation()
                    }
                    return [cold, time(run!)]
                }
                let oldFirst = i.isMultiple(of: 2)
                let first = oldFirst ? pair(previous) : pair(current)
                let second = oldFirst ? pair(current) : pair(previous)
                let values = oldFirst ? first + second : second + first
                for (j, value) in values.enumerated() {
                    try #require(value.1 == values[0].1)
                    if i >= 2 { samples[j].append(value.0) }
                }
            }
            let ms = samples.map { $0.sorted()[5] }
            print("BookmarkCore \(label) rows=3000 samples=11 previousColdMs=\(ms[0]) previousWarmMs=\(ms[1]) rustColdMs=\(ms[2]) rustWarmMs=\(ms[3])")
        }
        try measure("membership128") {
            { urls.map { url in entries.contains { $0.url == url } } }
        } current: {
            let index = BookmarkIndex(entries)
            return { urls.map { index.contains($0) } }
        }
        try measure("sidebar10") {
            let filter = SearchPrefilter(entries) { $0.title + $0.url }
            return { queries.map { query in
                filter.firstMatches(in: entries, containing: query, limit: 300) {
                    ($0.title + $0.url).localizedCaseInsensitiveContains(query)
                }
            } }
        } current: {
            let index = BookmarkIndex(entries)
            return { queries.map { index.sidebar($0) } }
        }
        try measure("palette10") {
            { queries.map { originalPalette(entries, $0) } }
        } current: {
            let index = BookmarkIndex(entries)
            return { queries.map { index.palette($0, limit: 5) } }
        }
    }
    #endif
}
