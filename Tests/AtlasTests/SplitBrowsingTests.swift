import AppKit
import Testing
import ChromiumBridge
@testable import Atlas

@MainActor private final class SplitFixtureView: NCChromiumView {
    override var browserReady: Bool { true }
    override var isLoading: Bool { false }
    var reloads = 0
    var closes = 0
    override func reload() { reloads += 1 }
    override func close() { closes += 1 }
    override func cancelResourceSleep() {}
}

@MainActor private final class SplitFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AtlasSplit-" + UUID().uuidString)
    let store: BrowserStore
    init() {
        let library = LibraryStore(directory: directory,
            vault: EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: MemoryVaultKeyStore()))
        store = BrowserStore(restoreSession: false, library: library)
    }
    func cleanup() {
        store.closeWindow()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor @Suite("Split screen browsing", .serialized)
struct SplitBrowsingTests {
    @Test("Group order survives shape, selection, tab movement and close changes")
    func selectAndClose() throws {
        let fixture = SplitFixture()
        defer { fixture.cleanup() }
        let store = fixture.store
        let home = store.selection
        let pages = (1...5).map { store.newTab(url: "https://fixture.test/\($0)") }
        let ids = pages.map(\.id)
        #expect(!store.setSplitPanes(ids))
        #expect(!store.setSplitPanes([ids[0], ids[0]]))
        #expect(!store.setSplitPanes([ids[0], home]))
        #expect(store.setSplitPanes(Array(ids.prefix(4))))
        #expect(store.selection == ids[0])
        #expect(store.moveTab(ids[0], to: ids[3], after: true))
        #expect(store.visibleTabs.map(\.id) == Array(ids.prefix(4)))
        store.select(ids[2])
        store.closeTab(ids[2])
        #expect(store.selection == ids[3])
        #expect(store.splitPaneIDs == [ids[0], ids[1], ids[3]])
        store.select(home)
        #expect(!store.splitActive)
        #expect(store.visibleTabs.map(\.id) == [home])
        store.closeTab(ids[3])
        #expect(store.selection == home)
        store.select(ids[1])
        #expect(store.splitActive)
        store.removeSplitPane(ids[1])
        #expect(store.selection == ids[0] && !store.splitActive)
        #expect(store.tabs.contains { $0 === pages[1] })
        let saved = try #require(store.library.restoreSession())
        #expect(saved.tabs.map(\.id) == store.tabs.map(\.id))
        #expect(saved.selection == store.selection)
    }

    @Test("An added site is staged, cancellation is safe and a private window cannot join")
    func choosePanes() throws {
        let fixture = SplitFixture()
        defer { fixture.cleanup() }
        let store = fixture.store
        let other = BrowserStore(isPrivate: true, restoreSession: false, library: store.library)
        defer { other.closeWindow() }
        let privatePage = other.newTab(url: "https://private.fixture.test")
        let original = store.newTab(url: "https://fixture.test")
        store.toggleSplit()
        #expect(store.showSplitPicker)
        let new = try #require(SplitChoice(address: "other.fixture.test"))
        #expect(SplitChoice(address: "file:///tmp/secret") == nil)
        #expect(SplitChoice(address: "https://user:password@fixture.test") == nil)
        #expect(!store.applySplitChoices([new, SplitChoice(tabID: privatePage.id)]))
        store.toggleSplit()
        #expect(!store.showSplitPicker && store.tabs.count == 2)
        #expect(store.applySplitChoices([SplitChoice(tabID: original.id), new]))
        #expect(store.visibleTabs.map(\.url) == [original.url, "https://other.fixture.test"])
        #expect(store.selection == original.id && store.tabs.count == 3)
        store.home()
        #expect(store.splitPaneIDs.isEmpty && store.selectedTab.isHome)
        store.closeWindow()
        #expect(!store.applySplitChoices([new, SplitChoice(tabID: store.tabs.last!.id)]))
        #expect(store.tabs.count == 3)
    }

    @Test("All visible pages wake, are protected from sleeping and reload independently")
    func wakeAndProtect() {
        let fixture = SplitFixture()
        defer { fixture.cleanup() }
        let store = fixture.store
        let first = store.newTab(url: "https://one.fixture.test")
        let second = store.newTab(url: "https://two.fixture.test", select: false)
        let left = SplitFixtureView(frame: .zero), right = SplitFixtureView(frame: .zero)
        first.webView = left
        second.isSleeping = true
        second.sleepingSince = Date()
        #expect(store.setSplitPanes([first.id, second.id]))
        #expect(!second.isSleeping && second.sleepingSince == nil)
        second.webView = right
        #expect(!store.canPutTabToSleep(second.id))
        store.reload()
        #expect(left.reloads == 1 && right.reloads == 0)
        store.select(second.id)
        store.reload()
        #expect(left.reloads == 1 && right.reloads == 1)
        #expect(!store.canPutTabToSleep(first.id))
        store.toggleSplit()
        #expect(store.canPutTabToSleep(first.id))
        #expect(left.closes == 0 && right.closes == 0)
        store.setSplitPanes([first.id, second.id])
        store.closeWindow()
        #expect(store.splitPaneIDs.isEmpty)
        #expect(left.closes == 1 && right.closes == 1)
    }

    @Test("Resizable panels stay inside the deck without overlapping")
    func geometry() {
        for count in 1...4 {
            for width in [CGFloat(305), 800, 1400] {
                for stacked in [false, true] {
                    let bounds = CGRect(x: 0, y: 0, width: width, height: 630)
                    let layout = SplitGeometry(size: bounds.size, count: count, stacked: stacked, column: 2, row: -1)
                    #expect(layout.cells.count == count)
                    let regions = layout.cells + [layout.rows, layout.columns].compactMap { $0 }
                    for (index, cell) in regions.enumerated() {
                        #expect(!cell.isEmpty && bounds.contains(cell))
                        let others = regions.dropFirst(index + 1)
                        let overlapping = others.contains { $0.intersects(cell) }
                        let handlesCross = count == 4 && index == count
                        #expect(overlapping == handlesCross)
                    }
                }
            }
        }
    }
}
