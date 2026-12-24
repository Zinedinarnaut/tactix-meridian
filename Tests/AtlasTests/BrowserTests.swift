import Foundation
import Testing
@testable import Atlas

@Suite("Browser address handling")
struct AddressResolverTests {
    @Test("Hostnames and local development addresses navigate directly")
    func directAddresses() throws {
        let cases: [(String, String)] = [
            ("  https://example.com/a?q=one  ", "https://example.com/a?q=one"),
            ("example.com", "https://example.com"),
            ("example.com:8443/docs", "https://example.com:8443/docs"),
            ("localhost", "http://localhost"),
            ("localhost:8080/path?q=test", "http://localhost:8080/path?q=test"),
            ("preview.localhost:3000", "http://preview.localhost:3000"),
            ("127.0.0.1:5173", "http://127.0.0.1:5173"),
            ("[::1]:8080", "http://[::1]:8080")
        ]
        for (input, expected) in cases {
            #expect(AddressResolver.directURL(input)?.absoluteString == expected)
        }
    }

    @Test("Empty text, search phrases, malformed ports, and executable schemes are not direct URLs")
    func rejectedDirectAddresses() {
        let values = ["", " \n ", "how to use SwiftUI", "javascript:alert(1)",
                      "data:text/html,<script>alert(1)</script>", "file:///etc/passwd",
                      "about:blank", "mailto:hello@example.com", "https://",
                      "example.com:invalid", "https:example.com"]
        for value in values { #expect(AddressResolver.directURL(value) == nil) }
        #expect(AddressResolver.resolve(" \n ", provider: .google) == nil)
    }

    @Test("Search preserves literal punctuation and Unicode without creating extra parameters")
    func encodedSearchQueries() throws {
        let query = "C++ & SwiftUI? #café / 你好"
        for provider in SearchProvider.allCases {
            let url = try #require(AddressResolver.resolve("  " + query + "\n", provider: provider))
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(components.scheme == "https")
            #expect(components.queryItems?.count == 1)
            #expect(components.queryItems?.first?.name == "q")
            #expect(components.queryItems?.first?.value == query)
            #expect(components.percentEncodedQuery?.contains("%2B%2B") == true)
            #expect(components.fragment == nil)
        }
    }

    @Test("Unsafe scheme text falls back to a web search rather than executing")
    func unsafeInputSearchFallback() throws {
        let url = try #require(AddressResolver.resolve("javascript:alert(1)", provider: .duckDuckGo))
        #expect(url.scheme == "https")
        #expect(url.host == "duckduckgo.com")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "javascript:alert(1)")
    }
}

@Suite("Browser library", .serialized)
@MainActor
struct LibraryStoreTests {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AtlasTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("Bookmark toggles persist and never create duplicate URLs")
    func bookmarksPersist() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = testLibrary(directory: directory)
        store.toggleBookmark(title: "Example", url: "https://example.com/")
        store.toggleBookmark(title: "Other", url: "https://example.org/")
        #expect(store.bookmarks.count == 2)
        #expect(store.bookmarks.first?.title == "Other")
        #expect(testLibrary(directory: directory).isBookmarked("https://example.com/"))

        store.toggleBookmark(title: "Changed title", url: "https://example.com/")
        #expect(!store.isBookmarked("https://example.com/"))
        store.toggleBookmark(title: "New title", url: "https://example.com/")
        #expect(store.bookmarks.filter { $0.url == "https://example.com/" }.count == 1)
        #expect(testLibrary(directory: directory).bookmarks.first?.title == "New title")
        store.toggleBookmark(title: "Empty", url: "")
        #expect(store.bookmarks.count == 2)
    }

    @Test("Netscape bookmark exports escape markup and import losslessly")
    func bookmarkHTMLRoundTrip() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = testLibrary(directory: directory.appendingPathComponent("source"))
        let title = "A \"quoted\" <title> & literal &lt; + café"
        let address = "https://example.com/search?q=one&two=2"
        store.toggleBookmark(title: title, url: address)
        let exportURL = directory.appendingPathComponent("bookmarks.html")
        try store.exportBookmarks(to: exportURL)
        let html = try String(contentsOf: exportURL, encoding: .utf8)
        #expect(html.contains("NETSCAPE-Bookmark-file-1"))
        #expect(html.contains("&quot;quoted&quot; &lt;title&gt; &amp; literal &amp;lt;"))
        #expect(html.contains("q=one&amp;two=2"))

        let imported = testLibrary(directory: directory.appendingPathComponent("destination"))
        try imported.importBookmarks(from: exportURL)
        try imported.importBookmarks(from: exportURL)
        #expect(imported.bookmarks.count == 1)
        #expect(imported.bookmarks.first?.title == title)
        #expect(imported.bookmarks.first?.url == address)
        #expect(testLibrary(directory: directory.appendingPathComponent("destination")).bookmarks.first?.title == title)
    }

    @Test("Bookmark imports handle nested titles and numeric entities while excluding non-web links")
    func bookmarkImportFormats() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let html = """
        <DL><p>
        <DT><A HREF='https://example.com/a?x=1&amp;y=2'><B>Caf&#233;</B> &#x1F680; &quot;read&quot;</A>
        <DT><a href="https://example.com/a?x=1&amp;y=2">Duplicate</a>
        <DT><A HREF="javascript:alert(1)">Unsafe</A>
        <DT><A HREF="file:///tmp/private">Local</A>
        </DL>
        """
        let url = directory.appendingPathComponent("input.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        let store = testLibrary(directory: directory)
        try store.importBookmarks(from: url)
        #expect(store.bookmarks.count == 1)
        #expect(store.bookmarks.first?.title == "Café 🚀 \"read\"")
        #expect(store.bookmarks.first?.url == "https://example.com/a?x=1&y=2")
    }

    @Test("History updates consecutive visits and clearing survives reload")
    func historyPersistenceAndClear() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = testLibrary(directory: directory)
        store.record(title: "First", url: "https://example.com/")
        let identity = try #require(store.history.first?.id)
        store.record(title: "Updated", url: "https://example.com/")
        #expect(store.history.count == 1)
        #expect(store.history.first?.id == identity)
        #expect(store.history.first?.title == "Updated")
        store.record(title: "Other", url: "https://example.org/")
        store.record(title: "No page", url: "http:missing-host")
        store.record(title: "Unsafe", url: "javascript:alert(1)")
        store.record(title: "", url: "https://example.net/")
        #expect(testLibrary(directory: directory).history.count == 2)
        store.clearHistory()
        #expect(store.history.isEmpty)
        #expect(testLibrary(directory: directory).history.isEmpty)
    }

    @Test("Page visibility blocks exact domains and subdomains, with normalized persistence")
    func blockedDomainBoundaries() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = testLibrary(directory: directory)
        store.setVisibility(host: " Example.COM. ", allowed: false)
        #expect(!store.canRead("https://example.com/article"))
        #expect(!store.canRead("https://www.example.com/article"))
        #expect(!store.canRead("https://nested.www.EXAMPLE.COM./article"))
        #expect(store.canRead("https://notexample.com/"))
        #expect(store.canRead("https://example.com.evil.test/"))
        #expect(!store.canRead("file://example.net/tmp/file"))
        #expect(!testLibrary(directory: directory).canRead("https://www.example.com/"))
        store.setVisibility(host: "EXAMPLE.com", allowed: true)
        #expect(store.canRead("https://www.example.com/"))
        #expect(testLibrary(directory: directory).canRead("https://example.com/"))
    }

    @Test("Saved sessions retain tab identities, pin state, and selection")
    func sessionPersistence() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = SavedTab(id: UUID(), url: "https://example.com/", title: "Example", isPinned: true)
        let second = SavedTab(id: UUID(), url: "", title: "New Tab", isPinned: false)
        testLibrary(directory: directory).saveSession(BrowserSession(tabs: [first, second], selection: second.id))
        let session = try #require(testLibrary(directory: directory).restoreSession())
        #expect(session.tabs.map(\.id) == [first.id, second.id])
        #expect(session.tabs.first?.isPinned == true)
        #expect(session.tabs.first?.url == first.url)
        #expect(session.selection == second.id)
    }
}

@Suite("Tab lifecycle", .serialized)
@MainActor
struct BrowserStoreTests {
    @Test("Normal windows with distinct injected libraries never merge saved sessions")
    func normalSessionIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-session-isolation-" + UUID().uuidString)
        let firstLibrary = testLibrary(directory: directory.appendingPathComponent("first"))
        let secondLibrary = testLibrary(directory: directory.appendingPathComponent("second"))
        let first = BrowserStore(restoreSession: false, library: firstLibrary)
        let second = BrowserStore(restoreSession: false, library: secondLibrary)
        defer { first.closeWindow(); second.closeWindow(); try? FileManager.default.removeItem(at: directory) }
        let firstTab = first.newTab(url: "https://first.fixture.test/")
        let secondTab = second.newTab(url: "https://second.fixture.test/")
        #expect(firstLibrary.restoreSession()?.tabs.contains { $0.id == firstTab.id } == true)
        #expect(firstLibrary.restoreSession()?.tabs.contains { $0.id == secondTab.id } == false)
        #expect(secondLibrary.restoreSession()?.tabs.contains { $0.id == secondTab.id } == true)
        #expect(secondLibrary.restoreSession()?.tabs.contains { $0.id == firstTab.id } == false)
    }

    @Test("A locked startup preserves saved tabs and merges them after unlock")
    func pendingEncryptedSessionRestore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-session-locked-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let vaultDirectory = directory.appendingPathComponent("Encrypted")
        let firstVault = EncryptedVault(directory: vaultDirectory, keyStore: keys)
        let original = LibraryStore(directory: directory, vault: firstVault)
        let saved = SavedTab(id: UUID(), url: "https://saved.fixture.test/", title: "Saved tab", isPinned: true)
        original.saveSession(BrowserSession(tabs: [saved], selection: saved.id))
        let sessionURL = try firstVault.recordURL(for: "browser-session")
        let before = try Data(contentsOf: sessionURL)
        keys.isLocked = true
        let lockedVault = EncryptedVault(directory: vaultDirectory, keyStore: keys)
        let lockedLibrary = LibraryStore(directory: directory, vault: lockedVault)
        let browser = BrowserStore(restoreSession: true, library: lockedLibrary)
        defer { browser.closeWindow(); try? FileManager.default.removeItem(at: directory) }
        #expect(browser.selectedTab.isHome)
        let new = browser.newTab(url: "https://new.fixture.test/")
        #expect(try Data(contentsOf: sessionURL) == before)
        keys.isLocked = false
        try await lockedVault.unlock()
        lockedLibrary.reload()
        browser.restoreEncryptedSessionIfNeeded()
        browser.saveSession()
        #expect(browser.tabs.filter { $0.id == saved.id }.count == 1)
        #expect(browser.tabs.contains { $0.id == new.id })
        #expect(browser.tabs.first(where: { $0.id == saved.id })?.isPinned == true)
        #expect(lockedLibrary.restoreSession()?.tabs.contains { $0.id == saved.id } == true)
        #expect(lockedLibrary.restoreSession()?.tabs.contains { $0.id == new.id } == true)
    }

    @Test("Saving another window immediately after unlock preserves the pending restored session")
    func anotherWindowSaveAfterUnlock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-windows-locked-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let encryptedDirectory = directory.appendingPathComponent("Encrypted")
        let seedVault = EncryptedVault(directory: encryptedDirectory, keyStore: keys)
        let seedLibrary = LibraryStore(directory: directory, vault: seedVault)
        let original = SavedTab(id: UUID(), url: "https://original.fixture.test/", title: "Original", isPinned: true)
        seedLibrary.saveSession(BrowserSession(tabs: [original], selection: original.id))
        keys.isLocked = true
        let vault = EncryptedVault(directory: encryptedDirectory, keyStore: keys)
        let library = LibraryStore(directory: directory, vault: vault)
        let pending = BrowserStore(restoreSession: true, library: library)
        let second = BrowserStore(restoreSession: false, library: library)
        defer { pending.closeWindow(); second.closeWindow(); try? FileManager.default.removeItem(at: directory) }
        keys.isLocked = false
        try await vault.unlock()
        library.reload()
        // Save before the first window's SwiftUI observation callback runs.
        let fresh = second.newTab(url: "https://fresh.fixture.test/")
        let saved = try #require(library.restoreSession())
        #expect(saved.tabs.contains { $0.id == original.id && $0.isPinned })
        #expect(saved.tabs.filter { $0.id == original.id }.count == 1)
        #expect(Set(saved.tabs.map(\.id)).count == saved.tabs.count)
        #expect(saved.tabs.contains { $0.id == fresh.id })
        #expect(pending.tabs.contains { $0.id == original.id })
    }

    @Test("Legacy duplicate tab identities keep every page with distinct selections")
    func duplicateSessionIdentities() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-duplicate-tabs-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = testLibrary(directory: directory)
        let duplicateID = UUID()
        library.saveSession(BrowserSession(tabs: [
            SavedTab(id: duplicateID, url: "https://one.fixture.test/", title: "One", isPinned: false),
            SavedTab(id: duplicateID, url: "https://two.fixture.test/", title: "Two", isPinned: true)
        ], selection: duplicateID))
        let browser = BrowserStore(restoreSession: true, library: library)
        defer { browser.closeWindow() }
        #expect(browser.tabs.count == 2)
        #expect(Set(browser.tabs.map(\.id)).count == 2)
        #expect(browser.tabs.map(\.url) == ["https://one.fixture.test/", "https://two.fixture.test/"])
        #expect(browser.tabs[1].isPinned)
    }

    @Test("Closing a locked restore window transfers the pending session to another normal window", arguments: [true, false])
    func closingLockedRestoreWindow(_ secondAlreadyExists: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-closed-locked-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let encryptedDirectory = directory.appendingPathComponent("Encrypted")
        let seedVault = EncryptedVault(directory: encryptedDirectory, keyStore: keys)
        let seedLibrary = LibraryStore(directory: directory, vault: seedVault)
        let original = SavedTab(id: UUID(), url: "https://retained.fixture.test/", title: "Retained", isPinned: false)
        seedLibrary.saveSession(BrowserSession(tabs: [original], selection: original.id))
        keys.isLocked = true
        let vault = EncryptedVault(directory: encryptedDirectory, keyStore: keys)
        let library = LibraryStore(directory: directory, vault: vault)
        let first = BrowserStore(restoreSession: true, library: library)
        var second = secondAlreadyExists ? BrowserStore(restoreSession: false, library: library) : nil
        first.closeWindow()
        if second == nil { second = BrowserStore(restoreSession: false, library: library) }
        let remaining = try #require(second)
        defer { remaining.closeWindow(); try? FileManager.default.removeItem(at: directory) }
        keys.isLocked = false
        try await vault.unlock()
        library.reload()
        let fresh = remaining.newTab(url: "https://remaining.fixture.test/")
        let restored = try #require(library.restoreSession())
        #expect(restored.tabs.contains { $0.id == original.id })
        #expect(restored.tabs.contains { $0.id == fresh.id })
    }

    @Test("Closing the selected tab chooses its neighbour and preserves other selections")
    func closingSelection() throws {
        // Private, non-restoring stores never read or write the user's session.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-tabs-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(isPrivate: true, restoreSession: false, library: testLibrary(directory: directory))
        let first = store.selectedTab
        let second = store.newTab(url: "https://example.com/")
        let third = store.newTab(url: "https://example.org/")
        store.select(second.id)
        store.closeTab(first.id)
        #expect(store.selection == second.id)
        store.closeTab(second.id)
        #expect(store.selection == third.id)
        #expect(store.tabs.count == 1)
        #expect(store.tabs.allSatisfy { $0.webView == nil })
    }

    @Test("Closing the last tab creates a fresh home tab and private tabs are not reopenable")
    func lastPrivateTab() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-tabs-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(isPrivate: true, restoreSession: false, library: testLibrary(directory: directory))
        let original = store.selection
        store.closeTab(original)
        #expect(store.tabs.count == 1)
        #expect(store.selection != original)
        #expect(store.selectedTab.isHome)
        let fresh = store.selection
        store.reopenClosedTab()
        #expect(store.selection == fresh)
        #expect(store.tabs.count == 1)
    }

    @Test("Keyboard tab cycling wraps and clears the page finder")
    func cyclingTabs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-tabs-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(isPrivate: true, restoreSession: false, library: testLibrary(directory: directory))
        let first = store.selection
        let second = store.newTab(select: false)
        #expect(store.selection == first)
        store.showFind = true
        store.selectNext(-1)
        #expect(store.selection == second.id)
        #expect(!store.showFind)
        store.selectNext(1)
        #expect(store.selection == first)
    }
}

@MainActor private enum TestLibraryKeys {
    static var stores: [String: MemoryVaultKeyStore] = [:]
}
@MainActor private func testLibrary(directory: URL) -> LibraryStore {
    // Foundation may add a trailing directory slash after the first write.
    let identity = directory.standardizedFileURL.path
    let keys = TestLibraryKeys.stores[identity] ?? MemoryVaultKeyStore()
    TestLibraryKeys.stores[identity] = keys
    return LibraryStore(directory: directory,
        vault: EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: keys))
}
