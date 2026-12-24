import Foundation
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// Operates on already validated, profile-local data. Callers commit the
/// resulting entries and deletion intents together after all records validate.
enum VisitMergeCore {
    enum Change {
        case remove(UUID)
        case upsert(LibraryEntry)
    }

    static func merge(_ visits: [LibraryEntry], changes: [Change]) -> [LibraryEntry] {
        guard !changes.isEmpty else { return visits }
        #if ATLAS_RUST_DOT
        if let merged = native(visits, changes: changes) { return merged }
        #endif
        return reference(visits, changes: changes)
    }

    // Also provides the baseline for parity and timing tests.
    static func reference(_ visits: [LibraryEntry], changes: [Change]) -> [LibraryEntry] {
        var result = visits
        for change in changes {
            switch change {
            case .remove(let id):
                result.removeAll { $0.id == id }
            case .upsert(let entry):
                result.removeAll { $0.id == entry.id }
                result.insert(entry, at: 0)
            }
            result = Array(result.sorted { $0.date > $1.date }.prefix(3_000))
        }
        return result
    }

    #if ATLAS_RUST_DOT
    static func native(_ visits: [LibraryEntry], changes: [Change]) -> [LibraryEntry]? {
        guard !changes.isEmpty else { return visits }
        func row(_ entry: LibraryEntry) -> AtlasVisitRow {
            AtlasVisitRow(id: entry.id.uuid, seconds: entry.date.timeIntervalSinceReferenceDate, removed: 0)
        }
        var rows: [AtlasVisitRow] = []
        rows.reserveCapacity(visits.count + changes.count)
        for visit in visits { rows.append(row(visit)) }
        for change in changes {
            switch change {
            case .remove(let id): rows.append(AtlasVisitRow(id: id.uuid, seconds: 0, removed: 1))
            case .upsert(let entry): rows.append(row(entry))
            }
        }

        var offsets = [Int](repeating: -1, count: min(rows.count, 3_000))
        let count = rows.withUnsafeBufferPointer { input in
            offsets.withUnsafeMutableBufferPointer { output in
                atlas_merge_visits(input.baseAddress, input.count, visits.count, output.baseAddress, output.count)
            }
        }
        guard (0...offsets.count).contains(count) else { return nil }
        var result: [LibraryEntry] = []
        result.reserveCapacity(count)
        for offset in offsets.prefix(count) {
            guard rows.indices.contains(offset) else { return nil }
            if offset < visits.count {
                result.append(visits[offset])
            } else {
                guard case .upsert(let entry) = changes[offset - visits.count] else { return nil }
                result.append(entry)
            }
        }
        return result
    }
    #endif
}
