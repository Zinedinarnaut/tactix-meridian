#if ATLAS_RUST_DOT
import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Encrypted session persistence", .serialized)
struct SessionCoreTests {
    private let key = "browser-session"

    private func sample(_ count: Int) -> BrowserSession {
        let tabs = (0..<count).map { i in
            SavedTab(id: UUID(), url: i % 7 == 0 ? "" : "https://fixture.example/\(i)/a%2Fb?key=🦀&lang=日本語",
                     title: "Tab \(i) \"quoted\"\n\0 ← a\\b \u{2028} café e\u{301}", isPinned: i % 5 == 0)
        }
        return BrowserSession(tabs: tabs, selection: tabs.last?.id)
    }

    private func same(_ a: BrowserSession?, _ b: BrowserSession) -> Bool {
        guard let a, a.selection == b.selection else { return false }
        return a.tabs.elementsEqual(b.tabs) {
            $0.id == $1.id && $0.url.utf8.elementsEqual($1.url.utf8) &&
                $0.title.utf8.elementsEqual($1.title.utf8) && $0.isPinned == $1.isPinned
        }
    }

    @Test func roundTripsThroughOriginalDecoder() throws {
        for n in [0, 1, 8, 512] {
            var value = sample(n)
            if n > 1 { value.tabs[0].id = value.tabs[1].id }
            for selection in [value.selection, nil, UUID()] {
                value.selection = selection
                let bytes = try #require(SessionCore.encode(value))
                let decoded = try JSONDecoder().decode(BrowserSession.self, from: bytes)
                #expect(same(decoded, value))
                let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                #expect((object["selection"] == nil) == (selection == nil))
            }
        }
    }

    @Test func encryptedWritesReopenAndNoOpVerifiesExistingFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: root, keyStore: keys)
        let url = try vault.recordURL(for: key)
        let old = sample(8)
        try vault.write(old, key: key)
        let library = LibraryStore(directory: root, vault: vault)
        #expect(same(library.restoreSession(), old))
        var changed = old
        changed.tabs.reverse()
        changed.selection = nil
        changed.tabs[0].isPinned.toggle()
        #expect(library.saveSession(changed))
        let before = try Data(contentsOf: url)
        #expect(library.saveSession(changed))
        #expect(try Data(contentsOf: url) == before)
        let reopened = EncryptedVault(directory: root, keyStore: keys)
        #expect(same(try reopened.read(BrowserSession.self, key: key), changed))
        let other = vault.scopedProfile(UUID())
        try FileManager.default.createDirectory(at: other.directory, withIntermediateDirectories: true)
        try before.write(to: other.recordURL(for: key))
        #expect(throws: VaultError.self) { try other.read(BrowserSession.self, key: "browser-session") }

        var bad = before
        bad[bad.count - 1] ^= 1
        try bad.write(to: url)
        #expect(!library.saveSession(changed))
        #expect(!library.storageAvailable)
        #expect(try Data(contentsOf: url) == bad)
    }

    @Test func staleWindowCannotOverwriteAnotherWriterOrApproveQuit() throws {
        for existingRecord in [false, true] {
            try checkStaleWindow(existingRecord: existingRecord)
        }
    }

    private func checkStaleWindow(existingRecord: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = EncryptedVault(directory: root, keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: root, vault: vault)
        let window = BrowserStore(library: library)
        defer { window.closeWindow() }
        if existingRecord { window.saveSession() }
        let newer = sample(9)
        try vault.write(newer, key: key)
        let url = try vault.recordURL(for: key)
        let snapshot = try Data(contentsOf: url)
        if !existingRecord { library.reload() } // Second window opens before the first save.
        #expect(!BrowserStore.prepareSessionsForQuit(in: library))
        BrowserStore.cancelSessionsQuit(in: library)
        library.reload() // Retry while the stale window still owns the tabs.
        #expect(!library.storageAvailable)
        #expect(!BrowserStore.prepareSessionsForQuit(in: library))
        BrowserStore.cancelSessionsQuit(in: library)
        window.closeWindow()
        #expect(try Data(contentsOf: url) == snapshot)
        #expect(same(try vault.read(BrowserSession.self, key: key), newer))

        // A new owner can restore the competing save and continue normally.
        library.reload()
        #expect(library.storageAvailable)
        let reopened = BrowserStore(library: library)
        defer { reopened.closeWindow() }
        #expect(reopened.tabs.map(\.id) == newer.tabs.map(\.id))
        #expect(BrowserStore.prepareSessionsForQuit(in: library))
        BrowserStore.cancelSessionsQuit(in: library)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func benchmarkPersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for n in [8, 512] {
            let first = sample(n)
            var second = first
            second.selection = second.tabs.first?.id
            for unchanged in [false, true] {
                let keys = MemoryVaultKeyStore()
                func vault(_ part: String) -> EncryptedVault {
                    EncryptedVault(directory: root.appendingPathComponent("\(n)-\(unchanged)-\(part)"), keyStore: keys)
                }
                let old = vault("old"), new = vault("new")
                try old.write(first, key: key)
                var baseline = try new.writeSession(first, previous: nil)
                var samples = [[Double](), [Double]()]
                for run in 0..<23 {
                    let current = unchanged || run % 2 == 1 ? first : second
                    for index in (run % 2 == 0 ? [0, 1] : [1, 0]) {
                        let start = ContinuousClock.now
                        if index == 0 {
                            try old.write(current, key: key)
                        } else {
                            baseline = try new.writeSession(current, previous: baseline)
                        }
                        let delta = start.duration(to: .now).components
                        if run >= 2 { samples[index].append(Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15) }
                    }
                    // Include both paths' own read-back in the timer, then verify
                    // compatibility separately via new readers with the same key.
                    for label in ["old", "new"] {
                        let restored = try vault(label).read(BrowserSession.self, key: key)
                        #expect(same(restored, current))
                    }
                }
                print("SessionCore tabs=\(n) unchanged=\(unchanged) samples=21 SwiftMs=\(samples[0].sorted()[10]) RustMs=\(samples[1].sorted()[10])")
            }
        }
    }
}
#endif
