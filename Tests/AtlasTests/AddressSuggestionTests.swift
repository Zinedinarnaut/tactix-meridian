import Foundation
import Testing
@testable import Atlas

@Suite("Address suggestions")
struct AddressSuggestionTests {
    private func visit(_ url: String, title: String = "Result", time: Double = 0) -> LibraryEntry {
        LibraryEntry(title: title, url: url, date: Date(timeIntervalSince1970: time))
    }

    @Test("Search terms decode form spaces, literal plus signs, and Unicode")
    func decoding() throws {
        let text = "C++ & Swift? #café / 你好"
        for provider in SearchProvider.allCases {
            let url = provider.url(for: text).absoluteString.replacingOccurrences(of: "%20", with: "+")
            let item = try #require(AddressSuggestions(history: [visit(url)]).matches("cafe Swift").first)
            #expect(item.isSearch)
            #expect(item.title == text)
        }
    }

    @Test("A repeated search uses the current provider and leaves old query parameters behind")
    func repeatSearch() throws {
        let old = visit("https://www.google.com.au/search?client=fixture&q=example.com&sourceid=old")
        let item = try #require(AddressSuggestions(history: [old]).matches("").first)
        #expect(item.destination(using: .duckDuckGo).absoluteString == "https://duckduckgo.com/?q=example.com")
    }

    @Test("Site queries stay URLs and executable or credential-bearing addresses are skipped")
    func safeSites() {
        let history = [
            visit("https://www.google.com.evil.test/search?q=unknown"),
            visit("https://www.google.com/settings?q=unrelated"),
            visit("https://duckduckgo.com:9000/?q=other"),
            visit("file:///tmp/fixture"), visit("javascript:alert(1)"),
            visit("https://name:pass@example.test/")
        ]
        let rows = AddressSuggestions(history: history).matches("")
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { !$0.isSearch })
        #expect(rows.first?.destination(using: .google).absoluteString == history.first?.url)
    }

    @Test("Search and page deduplication pick the newest visit, even for unordered imports")
    func recency() {
        let history = [
            visit("https://duckduckgo.com/?q=atlas", time: 10),
            visit("https://example.com/path", title: "Old", time: 20),
            visit("https://www.google.com/search?q=second", time: 11),
            visit("https://example.com/path", title: "New", time: 30),
            visit("https://www.google.com/search?q=Atlas", time: 12)
        ]
        let index = AddressSuggestions(history: history)
        #expect(index.matches("").map(\.title) == ["Atlas", "second", "New"])
        #expect(index.matches("NEW path").map(\.id) == [history[3].id])
        #expect(index.matches("absent").isEmpty)
    }

    @Test("Keyboard traversal has a neutral state for submitting the user's own text")
    func traversal() {
        let searches = (0..<10).map { visit("https://www.google.com/search?q=topic+\($0)") }
        let pages = (0..<10).map { visit("https://example.com/\($0)") }
        let rows = AddressSuggestions(history: searches + pages).matches("")
        #expect(rows.count == 7)
        #expect(rows.filter(\.isSearch).count == 5)
        #expect(AddressSuggestions.move(nil, down: true, in: rows) == rows.first?.id)
        #expect(AddressSuggestions.move(rows.first?.id, down: false, in: rows) == nil)
        #expect(AddressSuggestions.move(nil, down: false, in: rows) == rows.last?.id)
        #expect(AddressSuggestions.move(rows.last?.id, down: true, in: rows) == nil)
        #expect(AddressSuggestions.move(nil, down: true, in: []) == nil)
    }

    @MainActor @Test("Suggestions respect the profile, private mode, vault lock and cleared history")
    func privacy() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-address-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = MemoryVaultKeyStore()
        func library(_ name: String) -> LibraryStore {
            let root = directory.appendingPathComponent(name)
            let vault = EncryptedVault(directory: root.appendingPathComponent("vault"), keyStore: keys)
            return LibraryStore(directory: root, vault: vault)
        }
        let data = library("profile")
        data.record(title: "Search", url: "https://www.google.com/search?q=example")
        let normal = BrowserStore(restoreSession: false, library: data)
        let other = BrowserStore(restoreSession: false, library: library("other"))
        let secret = BrowserStore(isPrivate: true, restoreSession: false, library: data)
        keys.isLocked = true
        let locked = BrowserStore(restoreSession: false, library: library("profile"))
        defer { for store in [normal, other, secret, locked] { store.closeWindow() } }
        #expect(AddressSuggestions.history(for: normal).count == 1)
        #expect(AddressSuggestions.history(for: other).isEmpty)
        #expect(AddressSuggestions.history(for: secret).isEmpty)
        #expect(AddressSuggestions.history(for: locked).isEmpty)
        keys.isLocked = false
        data.clearHistory()
        #expect(AddressSuggestions.history(for: normal).isEmpty)
    }
}
