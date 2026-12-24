import Foundation
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// One immutable profile snapshot. The address bar and text search build
/// independent indexes on first use. A sidebar search never hashes every URL.
final class BookmarkIndex {
    private let entries: [LibraryEntry]
    private lazy var fallback = SearchPrefilter(entries) { $0.title + $0.url }

    init(_ entries: [LibraryEntry]) { self.entries = entries }

    #if ATLAS_RUST_DOT
    private final class URLs {
        let handle: OpaquePointer

        init?(_ entries: [LibraryEntry]) {
            guard (64...100_000).contains(entries.count) else { return nil }
            let keys = entries.map { UInt64(truncatingIfNeeded: $0.url.hashValue) }
            guard let handle = atlas_bookmarks_new(keys, keys.count) else { return nil }
            self.handle = handle
        }
        deinit { atlas_bookmarks_free(handle) }
    }

    private final class TextIndex {
        let handle: OpaquePointer

        init?(_ entries: [LibraryEntry]) {
            guard entries.count >= 64, let handle = atlas_history_new(entries.count) else { return nil }
            self.handle = handle
            for entry in entries {
                var text = entry.title + entry.url
                guard text.withUTF8({ atlas_history_append(handle, $0.baseAddress, $0.count) }) else { return nil }
            }
        }
        deinit { atlas_history_free(handle) }

        // Treat one term as an exact phrase, without Smart History syntax
        // or typo matching. Rust preserves non-ASCII rows for Foundation.
        func candidates(_ term: String, count: Int) -> [AtlasHistoryHit]? {
            var query = term.lowercased()
            var hits = [AtlasHistoryHit](repeating: AtlasHistoryHit(), count: count)
            let n = hits.withUnsafeMutableBufferPointer { output in
                query.withUTF8 { atlas_history_query(handle, $0.baseAddress, $0.count, 1,
                                                      output.baseAddress, output.count) }
            }
            guard (0...count).contains(n) else { return nil }
            hits.removeLast(count - n)
            return hits
        }
    }

    private lazy var urls = URLs(entries)
    private lazy var textIndex = TextIndex(entries)
    #endif

    func contains(_ url: String) -> Bool {
        #if ATLAS_RUST_DOT
        if let urls {
            let offset = atlas_bookmarks_find(urls.handle, UInt64(truncatingIfNeeded: url.hashValue))
            if offset == entries.count { return false }
            if entries.indices.contains(offset), entries[offset].url == url { return true }
            // A hash collision cannot hide or falsely mark a bookmark.
        }
        #endif
        return entries.contains { $0.url == url }
    }

    func sidebar(_ query: String) -> [LibraryEntry] {
        guard !query.isEmpty else { return Array(entries.prefix(300)) }
        return matches(candidateTerm: query, limit: 300) {
            ($0.title + $0.url).localizedCaseInsensitiveContains(query)
        }
    }

    func palette(_ query: String, limit: Int) -> [LibraryEntry] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let longest = terms.max(by: { $0.utf8.count < $1.utf8.count }) else { return [] }
        return matches(candidateTerm: longest, limit: limit) { entry in
            terms.allSatisfy { entry.title.localizedStandardContains($0) || entry.url.localizedStandardContains($0) }
        }
    }

    private func matches(candidateTerm term: String, limit: Int, verify: (LibraryEntry) -> Bool) -> [LibraryEntry] {
        guard limit > 0 else { return [] }
        #if ATLAS_RUST_DOT
        guard !term.isEmpty, term.utf8.allSatisfy({ (32...126).contains($0) }) else {
            var result: [LibraryEntry] = []
            for entry in entries where verify(entry) {
                result.append(entry)
                if result.count == limit { break }
            }
            return result
        }
        if let hits = textIndex?.candidates(term, count: entries.count) {
            var result: [LibraryEntry] = []
            for hit in hits {
                guard entries.indices.contains(hit.offset) else {
                    return fallback.firstMatches(in: entries, containing: term, limit: limit, matches: verify)
                }
                let entry = entries[hit.offset]
                if verify(entry) {
                    result.append(entry)
                    if result.count == limit { break }
                }
            }
            return result
        }
        #endif
        return fallback.firstMatches(in: entries, containing: term, limit: limit, matches: verify)
    }
}
