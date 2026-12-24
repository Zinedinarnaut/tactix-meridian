import Foundation
import ChromiumBridge
import Testing
@testable import Atlas

@MainActor @Suite("Mac browser controls", .serialized)
struct DesktopBrowsingTests {
    @Test func quitKeepsAllWindowsAndIgnoresLateCallbacks() throws {
        let fixture = DesktopFixture()
        defer { fixture.close() }
        let first = fixture.browser
        first.navigateToURL("https://first.example/")
        let second = BrowserStore(library: first.library)
        #expect(second.selectedTab.isHome)
        second.navigateToURL("https://second.example/")
        let ids = [first.selection, second.selection]
        BrowserStore.prepareSessionsForQuit(in: first.library)
        first.closeWindow()
        second.saveSession()
        second.closeWindow()
        second.closeWindow()
        first.saveSession()
        let saved = try #require(fixture.freshLibrary().restoreSession())
        #expect(saved.tabs.map(\.id) == ids)
        #expect(saved.selection == ids[1])
    }

    @Test func cancelledQuitAndReopeningLastWindowRetainTheSession() throws {
        let fixture = DesktopFixture()
        defer { fixture.close() }
        let first = fixture.browser
        first.navigateToURL("https://first.example/")
        BrowserStore.prepareSessionsForQuit(in: first.library)
        BrowserStore.cancelSessionsQuit(in: first.library)
        let extra = first.newTab(url: "https://after.example/")
        first.closeWindow()
        first.closeWindow()
        let reopened = BrowserStore(library: first.library)
        defer { reopened.closeWindow() }
        #expect(reopened.tabs.map(\.id) == first.tabs.map(\.id))
        #expect(reopened.selection == extra.id)
    }

    @Test func reorderingPreservesPageStateAndReopensInOrder() throws {
        let fixture = DesktopFixture()
        defer { fixture.close() }
        let browser = fixture.browser
        let first = browser.selectedTab
        let second = browser.newTab(url: "https://second.example/")
        let third = browser.newTab(url: "https://third.example/", select: false)
        let page = NCChromiumView(frame: .zero)
        second.webView = page
        third.isSleeping = true
        #expect(browser.moveTab(first.id, to: third.id, after: true))
        #expect(browser.tabs.map(\.id) == [second.id, third.id, first.id])
        #expect(browser.selectedTab === second && second.webView === page && third.isSleeping)
        browser.moveSelectedTab(by: 1)
        #expect(browser.tabs.map(\.id) == [third.id, second.id, first.id])
        #expect(browser.moveTab(first.id, to: third.id, after: false))
        #expect(browser.tabs.map(\.id) == [first.id, third.id, second.id])
        browser.togglePin(third)
        #expect(!browser.moveTab(second.id, to: third.id, after: false))
        #expect(!browser.moveTab(UUID(), to: third.id, after: false))
        #expect(!browser.moveTab(first.id, to: first.id, after: true))
        let expected = browser.tabs.map(\.id)
        #expect(expected == [third.id, first.id, second.id])
        browser.closeWindow()
        let restored = BrowserStore(restoreSession: true, library: fixture.freshLibrary())
        defer { restored.closeWindow() }
        #expect(restored.tabs.map(\.id) == expected)
        #expect(restored.tabs.first?.isPinned == true && restored.selection == second.id)
    }

    @Test func internalPageDoesNotEnterSessionOrSync() throws {
        let fixture = DesktopFixture()
        defer { fixture.close() }
        let browser = fixture.browser
        browser.navigateToURL("https://example.org/")
        let website = browser.selectedTab
        browser.openExtensions()
        let manager = browser.selectedTab
        #expect(manager.isExtensions && !manager.isHome && !manager.isWebsite)
        #expect(!browser.canPutTabToSleep(manager.id))
        browser.select(website.id)
        browser.openExtensions()
        #expect(browser.selectedTab === manager && browser.tabs.count == 2)
        #expect(browser.library.restoreSession()?.tabs.map(\.id) == [website.id])
        #expect(browser.library.restoreSession()?.selection == website.id)
        #expect(MacBrowserSyncAdapter(library: browser.library).syncSnapshot().values.count == 1)
        #expect(browser.library.history.isEmpty)
        browser.navigateToURL("chrome://extensions/")
        #expect(browser.selectedTab.isExtensions && browser.selectedTab.url.isEmpty)
        browser.navigateToURL("https://example.net/")
        #expect(manager.isWebsite && !manager.isExtensions)
        let privateStore = BrowserStore(isPrivate: true, library: browser.library)
        defer { privateStore.closeWindow() }
        privateStore.openExtensions()
        #expect(privateStore.tabs.count == 1 && privateStore.selectedTab.isHome)
    }

    @Test func downloadProgressTracksTransfersAndTerminalStates() throws {
        let fixture = DesktopFixture()
        defer { fixture.close() }
        let browser = fixture.browser
        let web = NCChromiumView(frame: .zero)
        browser.selectedTab.webView = web
        browser.chromiumView(web, didUpdateDownload: ["id": 3, "percent": -1, "name": "song.mp3"])
        var item = try #require(browser.downloads.first)
        #expect(item.progress == nil && item.active && item.fileURL == nil)
        browser.chromiumView(web, didUpdateDownload: ["id": 3, "name": "song.mp3", "paused": true,
            "receivedBytes": NSNumber(value: 5_000_000_000), "totalBytes": NSNumber(value: 10_000_000_000)])
        item = try #require(browser.downloads.first)
        #expect(browser.downloads.count == 1 && item.progress == 0.5 && item.paused && item.active)
        #expect(item.detail.hasPrefix("Paused"))
        browser.chromiumView(web, didUpdateDownload: ["id": 3, "name": "song.mp3", "complete": true, "path": "/tmp/renamed.mp3"])
        item = try #require(browser.downloads.first)
        #expect(item.progress == 1 && !item.active && item.name == "renamed.mp3")
        #expect(item.fileURL?.lastPathComponent == "renamed.mp3")
        browser.chromiumView(web, didUpdateDownload: ["id": 4, "interrupted": true, "path": "/tmp/stale"])
        #expect(browser.downloads.first?.active == false && browser.downloads.first?.fileURL == nil)
        browser.chromiumView(web, didUpdateDownload: ["id": 5, "cancelled": true])
        #expect(browser.downloads.allSatisfy { !$0.active })
        browser.chromiumView(web, didUpdateDownload: ["id": 6, "paused": true])
        browser.closeTab(browser.selection)
        #expect(browser.downloads.first?.interrupted == true && browser.downloads.first?.paused == false)
        #expect(browser.downloads.last?.complete == true)
    }
}

@MainActor private struct DesktopFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AtlasUI-" + UUID().uuidString)
    let keys = MemoryVaultKeyStore()
    let browser: BrowserStore
    init() {
        let vault = EncryptedVault(directory: directory, keyStore: keys)
        browser = BrowserStore(restoreSession: false, library: LibraryStore(directory: directory, vault: vault))
    }
    func freshLibrary() -> LibraryStore {
        LibraryStore(directory: directory, vault: EncryptedVault(directory: directory, keyStore: keys))
    }
    func close() {
        browser.closeWindow()
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("Drag destinations")
struct DragDestinationTests {
    @Test func adjacentMidpointsAndEdges() {
        let ids = [UUID(), UUID(), UUID(), UUID()]
        for stride in [CGFloat(44), 172, 41, 35] {
            func destination(_ steps: CGFloat) -> UUID? {
                TabDrag(source: ids[1], distance: stride * steps).destination(in: ids, stride: stride)
            }
            #expect(destination(0.45) == ids[1])
            #expect(destination(0.6) == ids[2])
            #expect(destination(-0.6) == ids[0])
            #expect(destination(-30) == ids.first)
            #expect(destination(30) == ids.last)
            #expect(TabDrag(source: UUID(), distance: stride).destination(in: ids, stride: stride) == nil)
        }
    }
}
