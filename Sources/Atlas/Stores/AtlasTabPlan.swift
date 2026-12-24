import Foundation
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// Native objects and identifiers stay on the Mac. The core sees one
/// temporary array of flags or times and may only suggest strip positions.
@MainActor
enum AtlasTabPlan {
    struct Candidate: Equatable {
        let id: UUID
        let slot: Int?

        // A previous inspection may have suspended while the user changed
        // tabs. Never inspect the replacement at a stale position.
        @MainActor func resolve(in tabs: [BrowserTab]) -> BrowserTab? {
            if let slot, tabs.indices.contains(slot), tabs[slot].id == id { return tabs[slot] }
            return tabs.first { $0.id == id }
        }
    }

    static func pinnedFirst(_ tabs: [BrowserTab]) -> [BrowserTab] {
        guard tabs.count > 1 else { return tabs }
        #if ATLAS_RUST_DOT
        let pins: [UInt8] = tabs.map { $0.isPinned ? 1 : 0 }
        var order = [Int](repeating: -1, count: tabs.count)
        if atlas_tabs_pinned_first(pins, tabs.count, &order) {
            // Require a stable permutation before replacing the entire
            // strip. Increasing indices within each group imply no repeats.
            var lastPinned = -1, lastOther = -1
            var result: [BrowserTab] = []
            result.reserveCapacity(tabs.count)
            for index in order {
                guard tabs.indices.contains(index) else { break }
                if pins[index] == 1 {
                    guard lastOther == -1, index > lastPinned else { break }
                    lastPinned = index
                } else {
                    guard index > lastOther else { break }
                    lastOther = index
                }
                result.append(tabs[index])
            }
            if result.count == tabs.count { return result }
        }
        #endif
        return tabs.sorted { $0.isPinned && !$1.isPinned }
    }

    /// Ordered candidates for inspection, never a decision to sleep. The
    /// browser rechecks eligibility and native page activity before release.
    static func inactive(_ tabs: [BrowserTab], now: Date, interval: TimeInterval) -> [Candidate] {
        let reference = now.timeIntervalSinceReferenceDate
        guard !tabs.isEmpty, reference.isFinite, interval.isFinite, interval > 0 else { return [] }
        #if ATLAS_RUST_DOT
        let times = tabs.map { $0.isSleeping ? Double.infinity : $0.lastActiveAt.timeIntervalSinceReferenceDate }
        var positions = [Int](repeating: -1, count: tabs.count)
        let count = atlas_tabs_inactive(times, tabs.count, reference, interval, &positions)
        guard (0...tabs.count).contains(count) else { return [] }
        var result: [Candidate] = []
        result.reserveCapacity(count)
        var previous = -1
        for slot in positions.prefix(count) {
            guard slot > previous, slot < tabs.count else { return [] }
            result.append(Candidate(id: tabs[slot].id, slot: slot))
            previous = slot
        }
        return result
        #else
        return tabs.indices.compactMap { slot in
            let tab = tabs[slot]
            guard !tab.isSleeping, tab.lastActiveAt.timeIntervalSinceReferenceDate.isFinite,
                  now.timeIntervalSince(tab.lastActiveAt) >= interval else { return nil }
            return Candidate(id: tab.id, slot: slot)
        }
        #endif
    }
}
