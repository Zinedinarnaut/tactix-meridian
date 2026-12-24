#if ATLAS_RUST_DOT
import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Rust sync mutation planning", .serialized)
struct SyncCoreTests {
    private func id(_ n: Int) -> UUID {
        let value = UInt32(truncatingIfNeeded: n) &* 2_654_435_761
        return UUID(uuid: (UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                           UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value),
                           0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0))
    }

    private func same(_ lhs: [BrowserSyncMutation], _ rhs: [BrowserSyncMutation]) -> Bool {
        lhs.elementsEqual(rhs) {
            $0.id == $1.id && $0.kind == $1.kind && $0.baseRevision == $1.baseRevision
                && $0.deleted == $1.deleted && $0.payload == $1.payload
        }
    }

    private func fixture(visits: Int, bookmarks: Int, tabs: Int) -> (BrowserSyncSnapshot, BrowserSyncLocalState) {
        var snapshot = BrowserSyncSnapshot()
        var state = BrowserSyncLocalState(userID: "fixture", deviceID: id(-1))
        for n in 0..<(visits + bookmarks + tabs) {
            let kind: BrowserSyncKind = n < visits ? .history : n < visits + bookmarks ? .bookmark : .tab
            let uuid = id(n)
            let key = BrowserSyncWire.key(kind, uuid)
            let payload = BrowserSyncPayload(title: "Café \(n)", url: "https://example.test/\(n % 100)",
                                             isPinned: kind == .tab ? n.isMultiple(of: 2) : nil)
            let deleted = n.isMultiple(of: 41)
            if !n.isMultiple(of: 31) {
                state.records[key] = .init(id: uuid, kind: kind,
                    deviceId: n.isMultiple(of: 7) ? id(-2) : state.deviceID,
                    revision: Int64(n + 1), deleted: deleted, payload: deleted ? nil : payload,
                    updatedAt: "2026-01-01T00:00:00Z")
                if !n.isMultiple(of: 5) { state.observed[key] = payload }
            }
            if kind != .tab && n.isMultiple(of: 37) { snapshot.deletedKeys.insert(key) }
            if n.isMultiple(of: 11) { continue }
            var current = payload
            if n.isMultiple(of: 13) { current.title = "Changed \(n)" }
            else if n.isMultiple(of: 3) { current.title = "Cafe\u{301} \(n)" }
            snapshot.values[key] = current
            snapshot.kinds[key] = kind
            snapshot.ids[key] = uuid
        }
        return (snapshot, state)
    }

    @Test func everyPacketPreservesOrderPayloadAndRevision() throws {
        let (snapshot, state) = fixture(visits: 2_000, bookmarks: 320, tabs: 144)
        let expected = BrowserSyncStore.swiftMutations(snapshot, state: state)
        let actual = try #require(SyncMutationPlanner.plan(snapshot, state: state))
        #expect(expected.count > 200)
        #expect(same(expected, actual))
        #expect(same(expected, BrowserSyncStore.mutations(snapshot, state: state)))
        #expect(actual.contains { $0.kind == .tab && $0.deleted })
        #expect(actual.contains { $0.kind == .history && $0.deleted && $0.baseRevision == 0 })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(actual) == encoder.encode(expected))
    }

    @Test func tabClosureNeedsOwnershipObservationAndAbsence() throws {
        var state = BrowserSyncLocalState(userID: "fixture", deviceID: id(-1))
        var snapshot = BrowserSyncSnapshot()
        let payload = BrowserSyncPayload(title: "A", url: "https://example.test/")
        for n in 0..<5 {
            let key = BrowserSyncWire.key(.tab, id(n))
            state.records[key] = .init(id: id(n), kind: .tab, deviceId: n == 1 ? id(-2) : state.deviceID,
                                       revision: .max, deleted: n == 2, payload: n == 2 ? nil : payload,
                                       updatedAt: "2026-01-01T00:00:00Z")
            if n != 3 { state.observed[key] = payload }
            if n == 4 { snapshot.add(.tab, payload: payload, id: id(n)) }
        }
        snapshot.deletedKeys.insert(BrowserSyncWire.key(.tab, id(700)))
        let actual = try #require(SyncMutationPlanner.plan(snapshot, state: state))
        #expect(actual.count == 1)
        #expect(actual.first?.id == id(0) && actual.first?.deleted == true)
        #expect(actual.first?.baseRevision == Int64.max)
    }

    @Test func emptyAndNoncanonicalSnapshotsNeverDropPendingWork() throws {
        let state = BrowserSyncLocalState(userID: "fixture", deviceID: id(-1))
        var snapshot = BrowserSyncSnapshot()
        let actual = try #require(SyncMutationPlanner.plan(snapshot, state: state))
        #expect(actual.isEmpty)
        snapshot.deletedKeys = ["history:" + id(1).uuidString.uppercased(), "invalid", BrowserSyncWire.key(.bookmark, id(2))]
        #expect(SyncMutationPlanner.plan(snapshot, state: state) == nil)
        let fallback = BrowserSyncStore.mutations(snapshot, state: state)
        #expect(fallback.count == 2)
        #expect(same(fallback, BrowserSyncStore.swiftMutations(snapshot, state: state)))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func benchmarkSyncMutationPlanning() throws {
        // Includes input preparation, bridge, selection, ordering and building
        // every outgoing mutation. Excludes snapshot capture, vault and network.
        let (snapshot, state) = fixture(visits: 3_000, bookmarks: 300, tabs: 120)
        let expected = BrowserSyncStore.swiftMutations(snapshot, state: state)
        func run(_ rust: Bool) throws -> Double {
            let start = ContinuousClock.now
            let result = rust ? SyncMutationPlanner.plan(snapshot, state: state)
                              : BrowserSyncStore.swiftMutations(snapshot, state: state)
            let elapsed = start.duration(to: .now).components
            let actual = try #require(result)
            try #require(same(actual, expected))
            return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        }
        _ = try run(true)
        var swift = [Double](), rust = [Double]()
        for iteration in 0..<21 {
            if iteration.isMultiple(of: 2) {
                swift.append(try run(false))
                rust.append(try run(true))
            } else {
                rust.append(try run(true))
                swift.append(try run(false))
            }
        }
        print("Sync mutation planning 3420 mixed rows, \(expected.count) mutations, 21 samples, median ms Swift=\(swift.sorted()[10]) Rust=\(rust.sorted()[10])")
    }
}
#endif
