import Foundation
import Testing
@testable import Atlas

@Suite("Local search filter")
struct SearchPrefilterTests {
    @Test("Reject impossible matches and stop after the requested number of verified rows")
    func pruning() {
        let rows = Array(repeating: "x", count: 1000) + ["before Z", "Z second", "Z third"]
        var examined = 0
        let index = SearchPrefilter(rows) { $0 }
        let results = index.firstMatches(in: rows, containing: "z", limit: 2) {
            examined += 1
            return $0.localizedStandardContains("z")
        }
        #expect(results == ["before Z", "Z second"])
        #if ATLAS_RUST_SEARCH
        #expect(examined == 2)
        #else
        #expect(examined == 1002)
        #endif
    }

    @Test("Partial terms, punctuation, Unicode and embedded controls match Foundation")
    func parity() {
        let rows = (0..<400).map { n in
            ["Notes 🗒", "Café", "Straße", "ＡＢＣ", "i\u{0}test", "CITY", "C++", "Cafe\u{301}", "İstanbul", "東京"][n % 10] + " / example.test/\(n)"
        }
        let index = SearchPrefilter(rows) { $0 }
        for q in ["", "🗒", "cafe", "CAFÉ", "strasse", "ABC", "Ａ", "i", "i\u{0}", "C++", "Example.Test/394",
                  "ISTANBUL", "東京", "京都", "/  ", " / example", "NOTES", "ß", "exAMple", "39", "\t", "other"] {
            let actual = index.firstMatches(in: rows, containing: q, limit: 300) { $0.localizedStandardContains(q) }
            #expect(actual == Array(rows.filter { $0.localizedStandardContains(q) }.prefix(300)))
        }
    }

    @MainActor @Test("Sidebar follows updates, clears and profile replacement even when lengths match")
    func sidebarSnapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-sidebar-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore())
        let history = (0..<360).map { LibraryEntry(title: "News \($0)", url: "https://daily.test/\($0)") }
        let bookmarks = (0..<80).map { LibraryEntry(title: "Guide \($0)", url: "https://guide.test/\($0)") }
        try vault.write(LibrarySitesRecord(bookmarks: bookmarks, history: history, deletions: []), key: "library-sites-v1")
        let library = LibraryStore(directory: directory, vault: vault)
        #expect(library.sidebarSites(history: true, query: "") == Array(history.prefix(300)))
        #expect(library.sidebarSites(history: true, query: "nEwS") == Array(history.prefix(300)))
        #expect(library.sidebarSites(history: true, query: "daily.test/359") == [history[359]])
        #expect(library.sidebarSites(history: false, query: "gUide") == bookmarks)
        #expect(library.sidebarSites(history: true, query: "gUide").isEmpty)
        library.record(title: "Replacement", url: history[0].url)
        #expect(library.history.count == 360)
        #expect(library.sidebarSites(history: true, query: "replacement").first?.id == history[0].id)
        library.removeBookmark(bookmarks[0].id)
        #expect(library.sidebarSites(history: false, query: "guide.test/0").isEmpty)
        library.clearHistory()
        #expect(library.sidebarSites(history: true, query: "replacement").isEmpty)
        #expect(library.sidebarSites(history: false, query: "guide.test/79") == [bookmarks[79]])
    }
}
