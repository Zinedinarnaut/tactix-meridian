#if ATLAS_RUST_DOT
import AtlasDotCore
import Foundation

/// Feed only UUIDs and facts about local records to the Rust planner. Payloads,
/// revisions and the durable pending request remain in their existing stores.
enum SyncMutationPlanner {
    private enum Source: UInt8 { case current, explicitDelete, cachedTab }

    private static func row(_ id: UUID, _ kind: BrowserSyncKind, _ source: Source) -> AtlasSyncRow {
        var row = AtlasSyncRow()
        row.id = id.uuid
        row.kind = switch kind { case .bookmark: 0; case .history: 1; case .tab: 2 }
        row.source = source.rawValue
        return row
    }

    /// nil requests a full Swift replan. It must never be treated as "no changes".
    static func plan(_ snapshot: BrowserSyncSnapshot, state: BrowserSyncLocalState) -> [BrowserSyncMutation]? {
        var rows: [AtlasSyncRow] = []
        var candidates: [BrowserSyncMutation] = []
        let size = snapshot.values.count + snapshot.deletedKeys.count
        rows.reserveCapacity(size)
        candidates.reserveCapacity(size)

        for (key, payload) in snapshot.values {
            guard let kind = snapshot.kinds[key], let id = snapshot.ids[key] else { continue }
            // The binary UUID ordering is valid only for canonical wire keys.
            guard key == BrowserSyncWire.key(kind, id) else { return nil }
            let previous = state.records[key]
            var current = row(id, kind, .current)
            current.deletion_pending = snapshot.deletedKeys.contains(key)
            current.previous_live = previous?.deleted == false
            current.payload_equal = previous?.payload == payload
            rows.append(current)
            candidates.append(.init(id: id, kind: kind, baseRevision: previous?.revision ?? 0,
                                    deleted: false, payload: payload))
        }
        for key in snapshot.deletedKeys {
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let kind = BrowserSyncKind(rawValue: String(parts[0])),
                  let id = UUID(uuidString: String(parts[1])) else { continue }
            guard key == BrowserSyncWire.key(kind, id) else { return nil }
            rows.append(row(id, kind, .explicitDelete))
            candidates.append(.init(id: id, kind: kind, baseRevision: state.records[key]?.revision ?? 0,
                                    deleted: true, payload: nil))
        }
        for record in state.records.values where record.kind == .tab {
            let key = record.key
            var cached = row(record.id, record.kind, .cachedTab)
            cached.previous_live = !record.deleted
            cached.local_device = record.deviceId == state.deviceID
            cached.observed = state.observed[key] != nil
            cached.present = snapshot.values[key] != nil
            rows.append(cached)
            candidates.append(.init(id: record.id, kind: .tab, baseRevision: record.revision,
                                    deleted: true, payload: nil))
        }

        var order = [Int](repeating: 0, count: rows.count)
        let count = rows.withUnsafeBufferPointer { input in
            order.withUnsafeMutableBufferPointer { output in
                atlas_sync_plan_mutations(input.baseAddress, input.count, output.baseAddress, output.count)
            }
        }
        guard (0...rows.count).contains(count) else { return nil }
        var result: [BrowserSyncMutation] = []
        result.reserveCapacity(count)
        for index in order.prefix(count) {
            guard candidates.indices.contains(index) else { return nil }
            result.append(candidates[index])
        }
        return result
    }
}
#endif
