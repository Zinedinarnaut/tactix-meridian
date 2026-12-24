import Foundation
import Testing
@testable import Atlas

@Suite("Browser export import")
struct BrowserImportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func parse(_ text: String, limits: BrowserImportLimits = .init()) throws -> BrowserImportPreview {
        try BrowserImportParser.parse(Data(text.utf8), now: now, limits: limits)
    }
    @Test("Safari, Chromium and Firefox bookmark exports retain Unicode, dates and escaped URLs")
    func browserBookmarkVariants() throws {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1><META charset="UTF-8"><DL><p>
        <DT><H3 ID="com.apple.ReadingList">Reading List</H3><DL><p>
        <DT><A HREF="https://EXAMPLE.com:443/?a=1&amp;b=2" ADD_DATE="1700000000" ICON="data:image/png,ignored">A <b>bold</b> &amp; &#x1F680; bookmark</A>
        <DT><a href='https://mozilla.example/path' add_date='1700000001'>日本語 &#233; &#x301;</a>
        <DT><A href=https://safari.example/path>Safari&nbsp;Reading List</A></DL></DL>
        """
        let result = try parse(html)
        #expect(result.entries.count == 3 && result.skippedCount == 0)
        #expect(result.entries[0].url == "https://example.com/?a=1&b=2")
        #expect(result.entries[0].title == "A bold & 🚀 bookmark")
        #expect(result.entries[0].date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(result.entries[1].title == "日本語 é ́")
        #expect(result.entries[2].title == "Safari Reading List" && result.entries[2].date == now)
        #expect(result.warnings.contains { $0.contains("flattened") })
    }
    @Test("Comments and raw script/style text cannot create imported links")
    func inertMarkupAndDuplicateAttributes() throws {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- <a href="https://comment.example/">Comment</a> -->
        <script>const s='</scripture><a href="https://script.example/">Fake</a>';</script>
        <style>p:after{content:'<a href="https://style.example/">Fake</a>'}</style>
        <a href="https://one.example/" HREF="javascript:alert(1)">Ambiguous</a>
        <a href="https://real.example/">&lt;strong&gt;Plain title&lt;/strong&gt;</a>
        """
        let result = try parse(html)
        #expect(result.entries.count == 1 && result.skippedCount == 1)
        #expect(result.entries[0].title == "<strong>Plain title</strong>")
        #expect(result.entries[0].url == "https://real.example/")
    }
    @Test("Unsafe schemes, embedded credentials, whitespace and control characters are excluded")
    func strictURLValidationAndCanonicalDuplicates() throws {
        let links = ["javascript:alert(1)", "data:text/html,example", "file:///tmp/private", "https://user:secret@example.com/", "https://example.com/a b", "https://example.com/&#10;x", "https://example.com:0/"]
        let html = "<!DOCTYPE NETSCAPE-Bookmark-file-1>" + links.map { "<a href=\"\($0)\">Excluded</a>" }.joined()
            + "<a href='https://EXAMPLE.com:443'>First</a><a href='https://example.com/'>Duplicate</a><a href='https://example.com/#section'>Section</a>"
        let result = try parse(html)
        #expect(result.skippedCount == links.count && result.duplicateCount == 1 && result.entries.count == 2)
        #expect(result.entries[0].title == "First" && result.entries[1].url.hasSuffix("#section"))
    }
    @Test("Safari history v1 preserves separate visits and refuses invalid dates")
    func safariHistorySchema() throws {
        let json = #"{"metadata":{"browser_name":"Safari","data_type":"history","schema_version":1},"history":[{"url":"https://example.com/","title":"Example","time_usec":1700000000123456,"visits_count":9},{"url":"https://example.com/","title":"Same visit","time_usec":1700000000123456},{"url":"https://example.com/","time_usec":1700000001123456},{"url":"file:///private","time_usec":1700000000123456},{"url":"https://bool.example/","time_usec":true},{"url":"https://future.example/","time_usec":99999999999999999}]}"#
        let result = try parse(json)
        #expect(result.sourceDescription == "Safari history JSON" && result.entries.count == 2)
        #expect(result.duplicateCount == 1 && result.skippedCount == 3)
        #expect(result.entries[1].title == "example.com")
        #expect(abs(result.entries[0].date.timeIntervalSince1970 - 1_700_000_000.123456) < 0.000001)
    }
    @Test("Chrome Takeout history ignores client identifiers and encrypted/unreadable rows")
    func chromeHistorySchema() throws {
        let result = try parse(#"{"Browser History":[{"url":"https://example.com","title":"Title","time_usec":1700000000123456,"client_id":"synthetic private device identifier","favicon_url":"https://tracker.example/favicon"},"Your data is encrypted and cannot be exported",{"url":"https://invalid.example/","time_usec":"not a timestamp"}]}"#)
        #expect(result.sourceDescription == "Chrome history JSON" && result.entries.count == 1 && result.skippedCount == 2)
        #expect(result.entries[0].url == "https://example.com/" && result.entries[0].kind == .history)
    }
    @Test("Unknown JSON schemas, payment files and excessive nesting are rejected")
    func unsupportedAndMalformedFiles() throws {
        for text in [#"{"metadata":{"data_type":"history","schema_version":2},"history":[]}"#, #"{"urls":["https://example.com/"]}"#] {
            #expect(throws: BrowserImportError.unsupportedHistory) { try parse(text) }
        }
        #expect(throws: BrowserImportError.unsupportedFormat) { try parse(#"{"metadata":{"data_type":"payment_cards","schema_version":1},"payment_cards":[]}"#) }
        #expect(throws: BrowserImportError.malformedFile) { try parse(String(repeating: "[", count: 65) + String(repeating: "]", count: 65)) }
        #expect(throws: BrowserImportError.malformedFile) { try parse("<a href='https://example.com/'>Unclosed") }
        #expect(throws: BrowserImportError.malformedFile) { try parse("<a href='https://example.com/>Unclosed quote</a>") }
        #expect(throws: BrowserImportError.archiveNeedsExpansion) { try BrowserImportParser.parse(Data([0x50,0x4b,0x03,0x04]), now: now) }
    }
    @Test("CSV supports quoted commas, quotes, Unicode and embedded line breaks")
    func quotedHistoryCSV() throws {
        let csv = "\u{feff}url,title,visited_at\r\n\"https://example.com/?q=a,b\",\"A \"\"quoted\"\",\nUnicode 🚀 title\",2023-11-14T22:13:20.123Z\r\nhttps://bad.example/,Bad,not-a-date\r\nhttps://short.example/,Missing column\r\n"
        let result = try parse(csv)
        #expect(result.entries.count == 1 && result.skippedCount == 2)
        #expect(result.entries[0].title == "A \"quoted\", Unicode 🚀 title")
        #expect(result.entries[0].url == "https://example.com/?q=a,b")
    }
    @Test("Explicit CSV timestamp units avoid guessing Unix versus Chromium epochs", arguments: ["time_usec", "timestamp_ms", "unix_seconds", "last_visit_time"])
    func explicitHistoryTimestampUnits(_ column: String) throws {
        let stamps = ["time_usec":"1700000000000000", "timestamp_ms":"1700000000000", "unix_seconds":"1700000000", "last_visit_time":"13344473600000000"]
        let result = try parse("url,title,\(column)\nhttps://example.com/,Example,\(stamps[column]!)\n")
        #expect(result.entries.count == 1 && result.entries[0].date == Date(timeIntervalSince1970: 1_700_000_000))
        let ambiguous = try parse("url,title,lastVisitTime\nhttps://example.com/,Example,13344473600000000\n")
        #expect(ambiguous.entries.isEmpty && ambiguous.skippedCount == 1)
    }
    @Test("Password CSVs and malformed or ambiguous CSV headers cannot enter history")
    func sensitiveCSVAndMalformedQuotes() throws {
        #expect(throws: BrowserImportError.sensitiveExport) { try parse("Title,URL,Username,Password\nExample,https://example.com/,synthetic,synthetic\n") }
        #expect(throws: BrowserImportError.unsupportedHistory) { try parse("url,title\nhttps://example.com/,Example\n") }
        #expect(throws: BrowserImportError.unsupportedHistory) { try parse("url,url,visited_at\nhttps://example.com/,https://example.com/,2023-11-14T22:13:20Z\n") }
        #expect(throws: BrowserImportError.malformedFile) { try parse("url,title,visited_at\nhttps://example.com/,\"Unclosed,2023-11-14T22:13:20Z") }
    }
    @Test("File, entry and field limits are enforced before accepting an oversized import")
    func importLimits() throws {
        var limits = BrowserImportLimits(); limits.maximumBytes = 3
        #expect(throws: BrowserImportError.fileTooLarge) { try parse("too large", limits: limits) }
        limits = .init(); limits.maximumEntries = 1
        #expect(throws: BrowserImportError.tooManyEntries) { try parse("<a href='https://a.example/'>A</a><a href='https://b.example/'>B</a>", limits: limits) }
        limits = .init(); limits.maximumFieldBytes = 5
        #expect(throws: BrowserImportError.malformedFile) { try parse("url,title,visited_at\nhttps://example.com/,Example,2023-11-14T22:13:20Z", limits: limits) }
        limits = .init(); limits.maximumTitleScalars = 3
        let skipped = try parse("<a href='https://example.com/'>Four</a>", limits: limits)
        #expect(skipped.entries.isEmpty && skipped.skippedCount == 1)
    }
    @Test("UTF-16 Safari-style exports are decoded only with an explicit byte-order mark")
    func utf16BookmarkExport() throws {
        let text = "<a href='https://example.com/'>日本語 🚀</a>"
        let data = Data([0xff,0xfe]) + (try #require(text.data(using: .utf16LittleEndian)))
        let result = try BrowserImportParser.parse(data, now: now)
        #expect(result.entries.first?.title == "日本語 🚀")
    }
    @Test("Additive merge retains original IDs/titles and never evicts existing history")
    func additiveMergeAndHistoryCapacity() throws {
        let originalBookmark = BrowserImportEntry(kind: .bookmarks, url: "https://EXAMPLE.com:443", title: "Keep my title", date: Date(timeIntervalSince1970: 100))
        let originalVisit = BrowserImportEntry(kind: .history, url: "https://old.example/", title: "Keep my old visit", date: Date(timeIntervalSince1970: 100))
        let bookmark = try parse("<a href='https://example.com/'>Different title</a><a href='https://new.example/'>New</a>")
        let visits = try parse(#"{"Browser History":[{"url":"https://visit1.example/","time_usec":1700000000000000},{"url":"https://visit2.example/","time_usec":1700000001000000},{"url":"https://visit3.example/","time_usec":1700000002000000}]}"#)
        let combined = BrowserImportPreview.combining([bookmark, visits])
        let plan = BrowserImportMerge.plan(combined, kinds: [.bookmarks,.history], existingBookmarks: [originalBookmark], existingHistory: [originalVisit], historyLimit: 2, now: now)
        #expect(plan.bookmarks[0] == originalBookmark && plan.bookmarks.count == 2)
        #expect(plan.history.contains(originalVisit) && plan.history.count == 2)
        #expect(plan.history[0].url == "https://visit3.example/")
        #expect(plan.receipt.bookmarksAdded == 1 && plan.receipt.duplicatesSkipped == 1)
        #expect(plan.receipt.historyAdded == 1 && plan.receipt.historyCapacitySkipped == 2)
        let second = BrowserImportMerge.plan(combined, kinds: [.bookmarks,.history], existingBookmarks: plan.bookmarks, existingHistory: plan.history, historyLimit: 2, now: now)
        #expect(second.receipt.totalAdded == 0 && second.bookmarks == plan.bookmarks && second.history == plan.history)
    }
    @Test("Category selection and manual invalid previews remain safe")
    func selectedCategoriesAndInvalidDates() throws {
        let entry = BrowserImportEntry(kind: .bookmarks, url: "javascript:alert(1)", title: "Bad", date: now)
        let infinite = BrowserImportEntry(kind: .history, url: "https://example.com/", title: "Bad date", date: Date(timeIntervalSince1970: .infinity))
        let bad = BrowserImportPreview.combining([BrowserImportPreview(entries: [entry, infinite])])
        let plan = BrowserImportMerge.plan(bad, kinds: [.bookmarks,.history], existingBookmarks: [], existingHistory: [], now: now)
        #expect(plan.receipt.invalidSkipped == 2 && plan.receipt.totalAdded == 0)
        let safe = try parse("<a href='https://example.com/'>Example</a>")
        let unselected = BrowserImportMerge.plan(safe, kinds: [.history], existingBookmarks: [], existingHistory: [], now: now)
        #expect(unselected.bookmarks.isEmpty && unselected.receipt.totalAdded == 0)
    }
    @Test @MainActor func selectedFilePreviewDoesNotWriteOrDeleteTheSourceAndCommitIsEncrypted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-import-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Bookmarks.html")
        let bytes = Data("<a href='https://selected-export.example/'>Synthetic imported bookmark</a>".utf8)
        try bytes.write(to: file)
        let data = try BrowserImportFileReader.read(file)
        let preview = try BrowserImportParser.parse(data, filename: file.lastPathComponent)
        #expect(try Data(contentsOf: file) == bytes)
        let vault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: directory.appendingPathComponent("library"), vault: vault)
        let first = try library.applyBrowserImport(preview, kinds: [.bookmarks])
        #expect(first.bookmarksAdded == 1 && library.bookmarks.count == 1)
        let encrypted = try Data(contentsOf: vault.recordURL(for: "library-sites-v1"))
        #expect(encrypted.range(of: Data("selected-export.example".utf8)) == nil)
        let reopened = LibraryStore(directory: directory.appendingPathComponent("library"), vault: vault)
        let second = try reopened.applyBrowserImport(preview, kinds: [.bookmarks])
        #expect(second.totalAdded == 0 && reopened.bookmarks.count == 1)
        #expect(try Data(contentsOf: file) == bytes)
        let passwordFile = directory.appendingPathComponent("Passwords.csv")
        let sensitive = Data("Title,URL,Username,Password\nFixture,https://example.com/,synthetic,synthetic\n".utf8)
        try sensitive.write(to: passwordFile)
        #expect(throws: BrowserImportError.sensitiveExport) { try BrowserImportFileReader.read(passwordFile) }
        #expect(try Data(contentsOf: passwordFile) == sensitive)
    }
}
