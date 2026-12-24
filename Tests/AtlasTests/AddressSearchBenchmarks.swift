import Foundation
import Testing
@testable import Atlas

@Suite("Address bar matching parity and performance")
struct AddressSearchBenchmarks {
    // IDs and dates are fixed so the same ordered results yield the same checksum.
    private func visit(_ n: Int, _ title: String, _ url: String) -> LibraryEntry {
        let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, UInt8(n >> 8), UInt8(n & 255)))
        return LibraryEntry(id: id, title: title, url: url, date: Date(timeIntervalSince1970: Double(n)))
    }

    @Test("Matching preserves the original titles, URLs, IDs and order")
    func parity() {
        var history = [
            visit(1, "Old", "https://example.test/collection"),
            visit(8, "New list", "https://example.test/collection"),
            visit(2, "  ", "https://fallback.test/"),
            visit(3, "Café Straße 東京", "https://travel.test/gallery"),
            visit(4, "Cafe\u{301} İSTANBUL", "https://culture.test/"),
            visit(5, "ＡＢＣ 📷", "https://photo.test/"),
            visit(6, "Search", "https://www.google.com/search?q=C%2B%2B+and+Swift"),
            visit(7, "Search", "https://duckduckgo.com/?q=c%2B%2B+and+swift"),
            visit(9, "Hidden", "https://user@example.test/private"),
            visit(10, "Invalid", "file:///tmp/item")
        ]
        for n in 11...22 {
            history.append(visit(n, "News \(n)", "https://daily.test/report/\(n)"))
            history.append(visit(n + 20, "Search", "https://www.google.com/search?q=news+\(n)"))
        }
        // Exercise the index above its minimum size for both sections.
        for n in 100...199 {
            history.append(visit(n, "Reference guide #\(n)", "https://docs.test/manual/\(n)"))
            history.append(visit(n + 100, "Search", "https://www.google.com/search?q=chapter+\(n)"))
        }
        let reference = OriginalAddressSuggestions(history: history)
        let current = AddressSuggestions(history: history)
        let queries = [
            "", " \t\n ", "news", "11", "NEWS \n report", "news news", "new list", "old", "fallback",
            "cafe", "CAFE\u{301}", "café gallery", "straße", "strasse", "東京", "İstanbul", "istanbul",
            "abc", "📷", "c++", "SWIFT C++", "user", "Invalid", "private", "hidden", "unmatched",
            "reference 100", "guide #125", "chapter 155", "test/col", "https://", "s\u{0}t", "list example", "example list", "news"
        ]
        for q in queries {
            #expect(current.matches(q) == reference.matches(q), "Query \(q.debugDescription)")
        }
    }

    private struct Sample {
        let build: Double
        let batch: Double
        let results: [[AddressSuggestion]]

        var checksum: UInt64 {
            var value: UInt64 = 0
            for rows in results {
                value = value &* 65_537 &+ UInt64(rows.count)
                for row in rows {
                    let id = row.id.uuid
                    value = value &* 65_537 &+ (UInt64(id.14) << 8) &+ UInt64(id.15)
                }
            }
            return value
        }
    }

    private func sample<Index>(_ queries: [String], build: () -> Index,
                               lookup: (Index, String) -> [AddressSuggestion]) -> Sample {
        func milliseconds(_ duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        }
        let clock = ContinuousClock()
        let start = clock.now
        let index = build()
        let ready = clock.now
        let rows = queries.map { lookup(index, $0) }
        let end = clock.now
        withExtendedLifetime(index) {}
        return Sample(build: milliseconds(ready - start), batch: milliseconds(end - ready), results: rows)
    }

    // Run separately to avoid concurrent tests. No wall-time assertion on shared hardware.
    // ATLAS_SEARCH_BENCHMARK=1 ./script/atlas_swift.sh test -c release --filter AddressSearchBenchmarks
    @Test("Search 3,000 synthetic visits", .enabled(if: ProcessInfo.processInfo.environment["ATLAS_SEARCH_BENCHMARK"] == "1"))
    func timing() throws {
        let topics = ["Atlas browser", "Rust guides", "SwiftUI", "Live music", "Weekend travel", "Café guide",
                      "Book reviews", "Home projects", "東京", "Science", "Recipes", "Local news", "Photography"]
        let history: [LibraryEntry] = (1...3000).reversed().map { n in
            let title = "\(topics[n % topics.count]) \(n)"
            if n % 5 == 0 {
                let provider: SearchProvider = n % 10 == 0 ? .google : .duckDuckGo
                return visit(n, title, provider.url(for: title).absoluteString)
            }
            return visit(n, title, "https://docs\(n % 9).example.test/articles/\(n)")
        }
        // Includes fast prefix hits, narrowing a search, a correction, a URL,
        // title and URL terms together, a rare old visit, Unicode and full misses.
        let queries = [
            "", "a", "at", "atl", "atla", "atlas", "atlas b", "atlas br", "atlas browser",
            "r", "ru", "rus", "rust", "rust gi", "rust g", "rust gu", "rust guides",
            "docs2", "swiftui docs2", "articles/106", "cafe", "CAFÉ guide", "東京", "no-such-article"
        ]
        func original() -> Sample {
            sample(queries, build: { OriginalAddressSuggestions(history: history) }) { $0.matches($1) }
        }
        func candidate() -> Sample {
            sample(queries, build: { AddressSuggestions(history: history) }) { $0.matches($1) }
        }
        func swiftScan() -> Sample {
            sample(queries, build: { OriginalAddressSuggestions(history: history) }) { $0.singlePass($1) }
        }
        // Balance all six launch orders to separate the cost of the old lazy
        // collection traversal from the effect of the Rust candidate filter.
        let orders = [[0,1,2], [2,1,0], [1,2,0], [0,2,1], [2,0,1], [1,0,2]]
        let implementations = [original, swiftScan, candidate]
        var measured = Array(repeating: [Sample](), count: 3)
        let warmups = 2, rounds = 12
        for i in 0..<(warmups + rounds) {
            let order = orders[i % orders.count]
            let results = order.map { implementations[$0]() }
            try #require(results[0].results == results[1].results && results[1].results == results[2].results)
            if i >= warmups {
                for (index, sample) in zip(order, results) { measured[index].append(sample) }
            }
        }
        func report(_ label: String, _ samples: [Sample]) {
            func median(_ values: [Double]) -> Double {
                let sorted = values.sorted(), m = sorted.count / 2
                return (sorted[m - 1] + sorted[m]) / 2
            }
            let build = median(samples.map(\.build))
            let batch = median(samples.map(\.batch))
            let total = median(samples.map { $0.build + $0.batch })
            print("AddressSearch \(label) visits=\(history.count) queries=\(queries.count) rounds=\(rounds) " +
                  "medianBuildMs=\(build) medianBatchMs=\(batch) medianTotalMs=\(total) checksum=\(samples[0].checksum)")
        }
        report("original", measured[0])
        report("singlePassSwift", measured[1])
        #if ATLAS_RUST_SEARCH
        report("rustFilter", measured[2])
        #else
        report("fallback", measured[2])
        #endif
    }
}

// Frozen Atlas 0.17 implementation for parity and like-for-like construction costs.
private struct OriginalAddressSuggestions {
    private var searches: [AddressSuggestion] = []
    private var pages: [AddressSuggestion] = []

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
        let matchingSearches = searches.lazy.filter { entry in
            terms.allSatisfy { entry.title.localizedStandardContains($0) }
        }.prefix(7)
        let matchingPages = pages.lazy.filter { entry in
            terms.allSatisfy { entry.title.localizedStandardContains($0) || entry.page?.absoluteString.localizedStandardContains($0) == true }
        }.prefix(7)
        let sites = Array(matchingPages)
        let phrases = Array(matchingSearches.prefix(7 - min(sites.count, 2)))
        return phrases + sites.prefix(7 - phrases.count)
    }
}

// Same early exit as the accelerated path, without fingerprinting or pruning.
private extension OriginalAddressSuggestions {
    func singlePass(_ query: String) -> [AddressSuggestion] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var sites = [AddressSuggestion](), phrases = [AddressSuggestion]()
        for page in pages {
            if terms.allSatisfy({ page.title.localizedStandardContains($0) || page.page?.absoluteString.localizedStandardContains($0) == true }) {
                sites.append(page)
                if sites.count == 7 { break }
            }
        }
        for phrase in searches {
            if terms.allSatisfy({ phrase.title.localizedStandardContains($0) }) {
                phrases.append(phrase)
                if phrases.count == 7 - min(sites.count, 2) { break }
            }
        }
        return phrases + sites.prefix(7 - phrases.count)
    }
}
