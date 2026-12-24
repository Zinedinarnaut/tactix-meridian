import Foundation
import Testing
@testable import Atlas

@Suite("Inbound visit merge")
struct VisitMergeCoreTests {
    private func visit(_ n: Int, _ second: Int) -> LibraryEntry {
        let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n >> 8), UInt8(n & 255)))
        return LibraryEntry(id: id, title: "Visit \(n) at \(second)", url: "https://example.test/\(n % 17)",
                            date: Date(timeIntervalSinceReferenceDate: Double(second)))
    }

    private func batch(_ count: Int) -> [VisitMergeCore.Change] {
        (0..<count).map { i in
            let row = visit((i * 127) % 4_000, (i * 719) % 3_500)
            return i % 5 == 0 ? .remove(row.id) : .upsert(row)
        }
    }

    @Test func preservesUnrelatedDuplicatesAndOrdersEqualTimestamps() {
        let a = visit(1, 0), b = visit(2, 10), c = visit(3, 0)
        let before = [a, b, c, visit(2, 1), a]
        let changes: [VisitMergeCore.Change] = [
            .upsert(visit(4, 0)), .upsert(visit(2, 0)), .remove(visit(4, 0).id), .upsert(visit(4, 0))
        ]
        #expect(VisitMergeCore.merge(before, changes: []) == before)
        #expect(VisitMergeCore.merge(before, changes: changes) == [visit(4, 0), visit(2, 0), a, c, a])
    }

    @Test func evictionIsFinalEvenIfANewerVisitIsThenDeleted() {
        let before = (0..<3_000).map { visit($0, $0) }
        let newest = visit(4_000, 4_000)
        let rows = VisitMergeCore.merge(before, changes: [.upsert(newest), .remove(newest.id)])
        #expect(rows == Array(before.dropFirst().reversed()))
    }

    @Test @MainActor func invalidMixedBatchLeavesBothCollectionsAndDeletionIntentsUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EncryptedVault(directory: root.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: root, vault: vault)
        let device = UUID()
        func record(_ kind: BrowserSyncKind, _ n: Int) -> BrowserSyncRecord {
            let row = visit(n, n)
            return .init(id: row.id, kind: kind, deviceId: device, revision: Int64(n), deleted: false,
                         payload: .init(title: row.title, url: row.url), updatedAt: BrowserSyncWire.timestamp(row.date))
        }
        try library.applySyncedRecords([record(.history, 1), record(.bookmark, 2), record(.history, 3)])
        library.removeHistory(visit(1, 1).id)
        let original = try Data(contentsOf: vault.recordURL(for: "library-sites-v1"))
        var removal = record(.history, 1)
        removal.deleted = true
        removal.payload = nil
        var invalid = record(.history, 6)
        invalid.payload?.url = "file:///invalid"
        #expect(throws: BrowserSyncError.self) {
            try library.applySyncedRecords([removal, record(.history, 4), record(.bookmark, 5), invalid])
        }
        #expect(library.bookmarks == [visit(2, 2)])
        #expect(library.history == [visit(3, 3)])
        #expect(library.syncDeletionIntents == [removal.key])
        #expect(try Data(contentsOf: vault.recordURL(for: "library-sites-v1")) == original)
        try library.applySyncedRecords([removal])
        #expect(library.syncDeletionIntents.isEmpty)
    }

    #if ATLAS_RUST_DOT
    @Test func matchesSwiftForUnsortedSourcesAndBatches() throws {
        for size in [0, 1, 125, 2_999, 3_000, 3_010] {
            let visits = (0..<size).map { visit($0 % 2_500, ($0 * 91) % 193) }
            let changes = batch(48)
            let actual = try #require(VisitMergeCore.native(visits, changes: changes))
            #expect(actual == VisitMergeCore.reference(visits, changes: changes))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func timing() throws {
        let visits = (0..<3_000).reversed().map { visit($0, $0) }
        for size in [1, 100] {
            let changes = batch(size)
            func measure(_ operation: () -> [LibraryEntry]?) throws -> (Double, [LibraryEntry]) {
                let start = ContinuousClock.now
                let result = operation()
                let elapsed = start.duration(to: .now).components
                return (Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15, try #require(result))
            }
            let reference = { VisitMergeCore.reference(visits, changes: changes) }
            let candidate = { VisitMergeCore.native(visits, changes: changes) }
            var swift = [Double](), rust = [Double]()
            for i in 0..<13 {
                let first = try measure(i.isMultiple(of: 2) ? reference : candidate)
                let second = try measure(i.isMultiple(of: 2) ? candidate : reference)
                try #require(first.1 == second.1)
                if i >= 2 {
                    swift.append(i.isMultiple(of: 2) ? first.0 : second.0)
                    rust.append(i.isMultiple(of: 2) ? second.0 : first.0)
                }
            }
            print("VisitMerge visits=3000 changes=\(size) rounds=11 SwiftMs=\(swift.sorted()[5]) RustMs=\(rust.sorted()[5])")
        }
    }
    #endif
}
