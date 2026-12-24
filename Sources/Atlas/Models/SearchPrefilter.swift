import Foundation
#if ATLAS_RUST_SEARCH
import AtlasSearch
#endif

/// A snapshot's row order must match the order used for lookup. The keys are
/// only hints: verify every surviving entry with the original platform matcher.
struct SearchPrefilter {
    #if ATLAS_RUST_SEARCH
    private let keys: [AtlasSearchKey]
    #endif

    init<Row>(_ rows: [Row], text: (Row) -> String) {
        #if ATLAS_RUST_SEARCH
        // Tiny lists are cheap to scan, including the default empty state.
        keys = rows.count < 64 ? [] : rows.map { row in
            var value = text(row)
            return value.withUTF8 { atlas_search_key($0.baseAddress, $0.count) }
        }
        #endif
    }

    private func candidates(_ term: String, count: Int) -> [Int]? {
        #if ATLAS_RUST_SEARCH
        guard !keys.isEmpty, keys.count == count, !term.isEmpty else { return nil }
        var text = term
        var usable = false
        let offsets = [Int](unsafeUninitializedCapacity: count) { output, initialized in
            let n = keys.withUnsafeBufferPointer { source in
                text.withUTF8 { query in
                    atlas_search_candidates(source.baseAddress, count, query.baseAddress, query.count, output.baseAddress)
                }
            }
            // Rust reports SIZE_MAX for inputs requiring full localized matching.
            usable = n >= 0 && n <= count
            initialized = usable ? n : 0
        }
        return usable ? offsets : nil
        #else
        return nil
        #endif
    }

    func firstMatches<Row>(in rows: [Row], containing term: String, limit: Int, matches: (Row) -> Bool) -> [Row] {
        guard limit > 0 else { return [] }
        var result = [Row]()
        func collect<Offsets: Sequence>(_ offsets: Offsets) where Offsets.Element == Int {
            for offset in offsets where matches(rows[offset]) {
                result.append(rows[offset])
                if result.count == limit { break }
            }
        }
        if let offsets = candidates(term, count: rows.count) {
            collect(offsets)
        } else {
            collect(rows.indices)
        }
        return result
    }
}
