import Foundation
import Observation
#if ATLAS_RUST_DOT
import AtlasDotCore

private final class TransferIndex {
    let handle = atlas_downloads_new()
    deinit { atlas_downloads_free(handle) }

    func record(_ item: DownloadItem, count: Int, active: inout Int) -> Int {
        atlas_downloads_upsert(handle, count, Int64(item.id), item.complete, item.canceled, item.interrupted, &active)
    }
}
#endif

/// One queue per window. File paths, Chromium callbacks, source-tab identities
/// and file operations stay native. Only transfer IDs and status flags cross.
@MainActor @Observable final class DownloadCore {
    // Publish one mutation for each callback. Internal lookups must not
    // register a SwiftUI dependency on every progress tick.
    @ObservationIgnored private var storage: [DownloadItem] = []
    var items: [DownloadItem] {
        access(keyPath: \.items)
        return storage
    }
    private(set) var activeCount = 0
    #if ATLAS_RUST_DOT
    private static let linearLimit = 64
    @ObservationIgnored private var index: TransferIndex? = TransferIndex()
    #endif

    /// List edits (clear or remove a recent download) invalidate old offsets.
    /// Keep Swift authoritative even for a malformed list with repeated IDs.
    func replace(with values: [DownloadItem]) {
        withMutation(keyPath: \.items) { storage = values }
        #if ATLAS_RUST_DOT
        let replacement = TransferIndex()
        var active = 0
        for (offset, item) in values.reversed().enumerated() {
            if replacement.record(item, count: offset, active: &active) != offset {
                index = nil
                activeCount = values.count(where: \.active)
                return
            }
        }
        index = replacement
        activeCount = active
        #else
        activeCount = values.count(where: \.active)
        #endif
    }

    func update(_ item: DownloadItem) {
        #if ATLAS_RUST_DOT
        if let index {
            let count = storage.count
            // A progress-only callback leaves the Rust index unchanged. For a
            // short list, locating this row locally costs less than a round trip.
            if count < Self.linearLimit, let slot = storage.firstIndex(where: { $0.id == item.id }),
               storage[slot].active == item.active {
                withMutation(keyPath: \.items) { storage[slot] = item }
                return
            }
            var active = 0
            let offset = index.record(item, count: count, active: &active)
            if offset == count {
                withMutation(keyPath: \.items) { storage.insert(item, at: 0) }
                activeCount = active
                return
            }
            if (0..<count).contains(offset) {
                let slot = count - 1 - offset
                if storage[slot].id == item.id {
                    withMutation(keyPath: \.items) { storage[slot] = item }
                    if activeCount != active { activeCount = active }
                    return
                }
            }
            self.index = nil
        }
        #endif
        withMutation(keyPath: \.items) {
            if let slot = storage.firstIndex(where: { $0.id == item.id }) {
                storage[slot] = item
            } else {
                storage.insert(item, at: 0)
            }
        }
        activeCount = storage.count(where: \.active)
    }

    var activeItems: [DownloadItem] {
        #if ATLAS_RUST_DOT
        if let index {
            if storage.count < Self.linearLimit { return items.filter(\.active) }
            let activeCount = self.activeCount
            if activeCount == 0 { return [] }
            var offsets = [Int](repeating: -1, count: activeCount)
            if atlas_downloads_active(index.handle, &offsets, activeCount) == activeCount {
                let list = items
                var result: [DownloadItem] = []
                result.reserveCapacity(activeCount)
                var previous = list.count
                for offset in offsets {
                    guard offset >= 0, offset < previous else { return list.filter(\.active) }
                    previous = offset
                    let item = list[list.count - 1 - offset]
                    guard item.active else { return list.filter(\.active) }
                    result.append(item)
                }
                return result
            }
        }
        #endif
        return items.filter(\.active)
    }

    func protects(_ tabID: UUID) -> Bool {
        activeItems.contains { $0.sourceTabID == nil || $0.sourceTabID == tabID }
    }

    func disconnect(_ tabID: UUID) {
        // Once the owning view closes Chromium stops delivering progress.
        for var item in activeItems where item.sourceTabID == tabID {
            item.paused = false
            item.interrupted = true
            update(item)
        }
    }
}
