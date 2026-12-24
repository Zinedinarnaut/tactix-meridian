import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Whiteboard tabs", .serialized)
struct WhiteboardTabTests {
    @Test func onePerWindowAndExcludedFromPageData() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let browser = fixture.browser
        browser.navigateToURL("https://example.org/")
        let original = browser.selectedTab
        browser.showFind = true
        browser.openWhiteboard()
        let board = browser.selectedTab
        #expect(board.isWhiteboard && !board.isHome && !board.isWebsite && !board.isExtensions)
        #expect(!browser.showFind && board.webView == nil && board.url.isEmpty)
        #expect(board.title == "Whiteboard" && board.tabSymbol == BrowserTab.InternalPage.whiteboard.symbol)
        #expect(await browser.currentContext() == nil)
        browser.toggleBookmark()
        browser.openExtensions()
        let manager = browser.selectedTab
        #expect(manager.isExtensions && !manager.isWhiteboard)
        #expect(!browser.canPutTabToSleep(board.id))
        browser.openWhiteboard()
        #expect(browser.selectedTab === board && browser.tabs.count == 3)
        let library = browser.library
        let saved = try #require(library.restoreSession())
        #expect(saved.tabs.map(\.id) == [original.id] && saved.selection == original.id)
        #expect(library.history.isEmpty && library.bookmarks.isEmpty)
        #expect(MacBrowserSyncAdapter(library: library).syncSnapshot().values.count == 1)

        let other = BrowserStore(library: library)
        defer { other.closeWindow() }
        other.openWhiteboard()
        #expect(other.selectedTab.isWhiteboard && other.selectedTab.id != board.id)
        browser.closeTab(board.id)
        browser.reopenClosedTab()
        #expect(browser.tabs.count == 2 && browser.selectedTab === manager)
        #expect(other.selectedTab.isWhiteboard)
    }

    @Test func homeAndWebsiteNavigationClearInternalState() {
        let fixture = Fixture()
        defer { fixture.close() }
        let browser = fixture.browser
        browser.openWhiteboard()
        let board = browser.selectedTab
        browser.navigateToURL("atlas://whiteboard")
        #expect(board.isWhiteboard && board.url.isEmpty)
        browser.navigateToURL("https://example.org/")
        #expect(board.isWebsite && board.internalPage == nil && board.url == "https://example.org/")
        browser.openWhiteboard()
        #expect(browser.selectedTab !== board && browser.selectedTab.isWhiteboard)
        browser.home()
        #expect(browser.selectedTab.isHome && browser.selectedTab.internalPage == nil)
    }

    @Test func privateAndClosedWindowsCannotOpenBoards() {
        let fixture = Fixture()
        defer { fixture.close() }
        let browser = fixture.browser
        let incognito = BrowserStore(isPrivate: true, library: browser.library)
        defer { incognito.closeWindow() }
        incognito.openWhiteboard()
        #expect(incognito.tabs.count == 1 && incognito.selectedTab.isHome)
        browser.closeWindow()
        browser.openWhiteboard()
        #expect(browser.tabs.count == 1 && browser.selectedTab.isHome)
    }

    @MainActor private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AtlasBoardTab-" + UUID().uuidString)
        let browser: BrowserStore
        init() {
            let vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
            browser = BrowserStore(restoreSession: false, library: LibraryStore(directory: directory, vault: vault))
        }
        func close() {
            browser.closeWindow()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
