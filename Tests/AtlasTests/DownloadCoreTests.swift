import Foundation
import Observation
import Testing
@testable import Atlas

/// Prior callback implementation, including the same Swift observation cost.
@MainActor @Observable private final class LegacyTransferQueue {
    var items: [DownloadItem] = []

    func update(_ item: DownloadItem) {
        if let i = items.firstIndex(where: { $0.id == item.id }) {
            items[i] = item
        } else {
            items.insert(item, at: 0)
        }
    }
}

@MainActor
@Suite("Window download tracking", .serialized)
struct DownloadCoreTests {
    private func transfer(_ id: Int, tab: UUID? = nil, done: Bool = false) -> DownloadItem {
        DownloadItem(id: id, name: "Fixture \(id)", path: "", percent: -1, complete: done,
                     canceled: false, sourceTabID: tab)
    }

    @Test func updatesKeepOriginalOrderingAndFileMetadata() {
        let queue = DownloadCore()
        let old = LegacyTransferQueue()
        let owners = [UUID(), UUID()]
        for step in 0..<480 {
            var item = transfer(step % 83, tab: owners[step % 2])
            item.percent = step % 103
            item.complete = step % 4 == 0
            item.canceled = step % 6 == 0
            item.interrupted = step % 7 == 0
            item.paused = step % 3 == 0
            item.path = "/tmp/transfer-\(step)"
            item.receivedBytes = Int64(step) * 1_000_000_000
            item.totalBytes = 240_000_000_000
            old.update(item)
            queue.update(item)
            let expected = old.items.filter(\.active)
            #expect(queue.items == old.items)
            #expect(queue.activeItems == expected)
            #expect(queue.activeCount == expected.count)
            #expect(queue.activeItems.map(\.progress) == expected.map(\.progress))
        }
    }

    @Test func disconnectInterruptsOnlyItsActiveTransfersAndRetainsUnknownOwners() {
        let queue = DownloadCore()
        let owner = UUID(), other = UUID()
        var paused = transfer(1, tab: owner)
        paused.paused = true
        let completed = transfer(2, tab: owner, done: true)
        let second = transfer(3, tab: other)
        queue.replace(with: [paused, completed, second])
        #expect(queue.protects(owner))
        #expect(!queue.protects(UUID()))
        queue.disconnect(owner)
        #expect(!queue.protects(owner))
        #expect(queue.protects(other))
        #expect(queue.activeItems == [second])
        #expect(queue.items[0].interrupted && !queue.items[0].paused)
        #expect(queue.items[1] == completed)
        queue.update(transfer(4))
        queue.disconnect(other)
        #expect(queue.protects(owner) && queue.activeCount == 1)
    }

    @Test func anObservedListRefreshesEvenWhenOnlyBytesChange() {
        let queue = DownloadCore()
        for count in [8, 64, 512] {
            queue.replace(with: (0..<count).map { transfer($0) })
            let changed = DispatchSemaphore(value: 0)
            _ = withObservationTracking { queue.activeItems } onChange: { changed.signal() }
            var next = transfer(1)
            next.receivedBytes = 1234
            queue.update(next)
            #expect(changed.wait(timeout: .now()) == .success)
            #expect(queue.activeItems[1].receivedBytes == 1234)
            #expect(queue.activeCount == count)
        }
    }

    @Test func listEditsAndWindowIsolation() {
        let first = DownloadCore(), other = DownloadCore()
        let recent = transfer(1, done: true), current = transfer(2)
        first.update(current)
        first.update(recent)
        other.update(transfer(2, done: true))
        first.replace(with: first.items.filter(\.active))
        first.update(transfer(2, done: true))
        #expect(first.items.count == 1 && first.activeCount == 0)
        first.replace(with: [])
        first.update(current)
        #expect(first.activeItems == [current])
        #expect(other.activeItems.isEmpty)
        first.replace(with: [recent, current, recent])
        first.update(transfer(1))
        #expect(first.items == [transfer(1), current, recent])
        #expect(first.activeCount == 2)
    }

    #if ATLAS_RUST_DOT
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func benchmarkDownloadUpdates() {
        for count in [8, 512] {
            // Four simultaneous transfers interleaved with earlier and later
            // completions. Model 128 callbacks per transfer with pauses.
            let ids = [0, count / 3, count * 2 / 3, count - 1]
            let owner = UUID()
            let initial = (0..<count).map { transfer($0, tab: owner, done: !ids.contains($0)) }
            var updates: [DownloadItem] = []
            for tick in 1...128 {
                for id in ids {
                    var item = initial[id]
                    item.paused = tick % 24 == 0
                    item.totalBytes = 12_800_000_000
                    item.receivedBytes = Int64(tick) * 100_000_000
                    item.complete = tick == 128
                    updates.append(item)
                }
            }
            for display in [false, true] {
                var original: [Double] = [], indexed: [Double] = []
                for round in 0..<23 {
                    let legacy = LegacyTransferQueue()
                    let core = DownloadCore()
                    legacy.items = initial
                    core.replace(with: initial)
                    var a = 0.0, b = 0.0
                    for useIndex in [round.isMultiple(of: 2), !round.isMultiple(of: 2)] {
                        let start = ContinuousClock.now
                        if useIndex {
                            for item in updates {
                                core.update(item)
                                if display && core.activeCount > 0 {
                                    b += core.activeItems.first?.progress ?? 0
                                }
                            }
                        } else {
                            for item in updates {
                                legacy.update(item)
                                if display && legacy.items.contains(where: \.active) {
                                    a += legacy.items.filter(\.active).first?.progress ?? 0
                                }
                            }
                        }
                        let elapsed = start.duration(to: .now).components
                        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                        if round >= 2 {
                            if useIndex { indexed.append(ms) } else { original.append(ms) }
                        }
                    }
                    precondition(a == b && core.items == legacy.items && core.activeCount == 0)
                }
                print("DownloadCore rows=\(count) updates=\(updates.count) display=\(display) samples=21 SwiftMs=\(original.sorted()[10]) RustMs=\(indexed.sorted()[10])")
            }
        }
    }
    #endif
}
