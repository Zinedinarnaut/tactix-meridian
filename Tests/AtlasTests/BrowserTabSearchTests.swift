import Foundation
import Testing
import ChromiumBridge
@testable import Atlas

@MainActor private final class SearchFixtureView: NCChromiumView {
    var closes = 0
    var reloads = 0
    override func close() { closes += 1 }
    override func reload() { reloads += 1 }
}

@Suite("Profile-scoped tab search", .serialized)
@MainActor struct BrowserTabSearchTests {
    private func library(_ directory: URL) -> LibraryStore {
        LibraryStore(directory: directory.appendingPathComponent("library"),
            vault: EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore()))
    }
    @Test("Title and address search matches every term, ignoring case and diacritics")
    func query() {
        #expect(BrowserTabSearchIndex.matches(title: "Café notes", url: "https://example.com/Project", query: "CAFE project"))
        #expect(BrowserTabSearchIndex.matches(title: "Notes", url: "https://example.com/", query: " \n "))
        #expect(!BrowserTabSearchIndex.matches(title: "Notes", url: "https://example.com/", query: "notes absent"))
    }
    @Test("Normal windows search only the current profile; private search is current-window only")
    func scopes() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-tab-search-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = library(directory), profile = UUID().uuidString
        let current = BrowserStore(profileIdentifier: profile, restoreSession: false, library: data)
        let other = BrowserStore(profileIdentifier: profile, restoreSession: false, library: data)
        let separate = BrowserStore(profileIdentifier: UUID().uuidString, restoreSession: false, library: data)
        let privateWindow = BrowserStore(profileIdentifier: profile, isPrivate: true, restoreSession: false, library: data)
        let secondPrivate = BrowserStore(profileIdentifier: profile, isPrivate: true, restoreSession: false, library: data)
        defer { for store in [current, other, separate, privateWindow, secondPrivate] { store.closeWindow() } }
        let mine = current.newTab(url: "https://mine.fixture/"), theirs = other.newTab(url: "https://other.fixture/")
        _ = separate.newTab(url: "https://separate.fixture/")
        let ephemeral = privateWindow.newTab(url: "https://private.fixture/")
        _ = secondPrivate.newTab(url: "https://second-private.fixture/")
        let results = BrowserTabSearchIndex.results(for: current, query: "fixture")
        #expect(Set(results.map { $0.tab.id }) == [mine.id, theirs.id])
        #expect(results.first?.currentWindow == true && results.last?.currentWindow == false)
        #expect(BrowserTabSearchIndex.results(for: privateWindow, query: "fixture").map { $0.tab.id } == [ephemeral.id])
        let foreignTab = separate.newTab(url: "https://foreign.fixture/", select: false)
        let foreign = BrowserTabSearchResult(store: separate, tab: foreignTab, currentWindow: false)
        let before = separate.selection
        BrowserTabSearchIndex.activate(foreign, from: current)
        #expect(separate.selection == before && current.selection == mine.id)
    }
    @Test("Switching from search preserves the existing loading page and never reloads or closes it")
    func preservesWork() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-tab-selection-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let browser = BrowserStore(restoreSession: false, library: library(directory))
        defer { browser.closeWindow() }
        let original = browser.newTab(url: "https://unfinished.fixture/")
        let web = SearchFixtureView(frame: .zero); original.webView = web; original.isLoading = true
        let destination = browser.newTab(url: "https://destination.fixture/", select: false)
        let result = try #require(BrowserTabSearchIndex.results(for: browser, query: "destination").first)
        BrowserTabSearchIndex.activate(result, from: browser)
        #expect(browser.selection == destination.id && original.webView === web && original.isLoading)
        #expect(web.closes == 0 && web.reloads == 0)
        browser.closeTab(destination.id)
        let retainedSelection = browser.selection
        BrowserTabSearchIndex.activate(result, from: browser)
        #expect(browser.selection == retainedSelection && !browser.tabs.contains { $0.id == destination.id })
    }
    @Test("The window uses its injected profile search-engine preferences")
    func preferences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-search-defaults-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "Atlas.profile-search-test." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(SearchProvider.duckDuckGo.rawValue, forKey: "searchProvider")
        let browser = BrowserStore(restoreSession: false, library: library(directory), resourceDefaults: defaults)
        defer { browser.closeWindow() }
        #expect(browser.searchProvider == .duckDuckGo)
    }
}
