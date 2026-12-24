import Foundation
import SQLite3
import Testing
@testable import Atlas

@Suite("Automatic installed-browser import", .serialized)
struct InstalledBrowserImportTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_100)

    @Test func discoveryFindsNamedProfilesWithoutScanningOtherBrowserStorage() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), applications = root.appendingPathComponent("Applications")
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        for path in [applications.appendingPathComponent("Google Chrome.app"), applications.appendingPathComponent("Safari.app"),
                     chrome.appendingPathComponent("Default"), chrome.appendingPathComponent("Profile 1"), chrome.appendingPathComponent("Service Worker"),
                     home.appendingPathComponent("Library/Application Support/Firefox/Profiles/fixture.default"),
                     home.appendingPathComponent("Library/Safari/Profiles/fixture-profile")] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
        try Data("{\"profile\":{\"info_cache\":{\"Default\":{\"name\":\"Personal\"},\"Profile 1\":{\"name\":\"Work\"}}}}".utf8)
            .write(to: chrome.appendingPathComponent("Local State"))
        try Data("[Profile0]\nName=Main\nIsRelative=1\nPath=Profiles/fixture.default\n[ProfileEscape]\nName=Ignore\nIsRelative=1\nPath=../../../outside\n".utf8)
            .write(to: home.appendingPathComponent("Library/Application Support/Firefox/profiles.ini"))
        let found = await InstalledBrowserDiscovery.discover(home: home, applications: [applications])
        let chromeProfiles = found.sources.filter { $0.browserName == "Google Chrome" }
        #expect(Set(chromeProfiles.map(\.profileName)) == ["Personal", "Work"])
        #expect(chromeProfiles.allSatisfy { $0.applicationURL?.lastPathComponent == "Google Chrome.app" && $0.availableKinds == [.bookmarks, .history] })
        #expect(found.sources.filter { $0.engine == .firefox }.map(\.profileName) == ["Main"])
        #expect(found.sources.filter { $0.engine == .safari }.count == 2)
        let namedSafari = try #require(found.sources.first { $0.engine == .safari && $0.profileName != "Default" })
        #expect(namedSafari.availableKinds == [.history])
        #expect(found.warnings.contains { $0.contains("Choose Default") && $0.contains("shared Safari bookmarks") })
        #expect(!found.sources.contains { $0.profileName == "Ignore" || $0.profileName == "Service Worker" })
        let again = await InstalledBrowserDiscovery.discover(home: home, applications: [applications])
        #expect(found.sources.map(\.id) == again.sources.map(\.id))
    }

    @Test @MainActor func chromeWALReaderImportsIntoEncryptedLibraryAndDeduplicatesAfterReopen() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bookmarkBytes = try chromeBookmarks(in: root)
        let databaseURL = root.appendingPathComponent("History")
        let writer = try chromeHistory(databaseURL)
        defer { sqlite3_close(writer) }
        let wal = URL(fileURLWithPath: databaseURL.path + "-wal")
        let originalDatabase = try Data(contentsOf: databaseURL), originalWAL = try Data(contentsOf: wal)
        #expect(!originalWAL.isEmpty)
        let source = InstalledBrowserImportSource(browserName: "Chrome fixture", profileName: "Personal", engine: .chromium, directory: root)
        let preview = try await InstalledBrowserImportReader.preview(source: source, now: now)
        #expect(preview.count(.bookmarks) == 1 && preview.count(.history) == 2)
        #expect(preview.skippedCount == 2 && preview.duplicateCount == 1)
        #expect(preview.entries.filter { $0.kind == .history }.allSatisfy { abs($0.date.timeIntervalSince1970 - 1_700_000_000) < 61 })
        #expect(try Data(contentsOf: root.appendingPathComponent("Bookmarks")) == bookmarkBytes)
        #expect(try Data(contentsOf: databaseURL) == originalDatabase)
        #expect(try Data(contentsOf: wal) == originalWAL)
        let keys = MemoryVaultKeyStore(), encryptedDirectory = root.appendingPathComponent("encrypted")
        let vault = EncryptedVault(directory: encryptedDirectory, keyStore: keys)
        let library = LibraryStore(directory: root.appendingPathComponent("library"), vault: vault)
        let receipt = try library.applyBrowserImport(preview, kinds: [.bookmarks, .history])
        #expect(receipt.bookmarksAdded == 1 && receipt.historyAdded == 2)
        let ciphertext = try Data(contentsOf: vault.recordURL(for: "library-sites-v1"))
        #expect(ciphertext.range(of: Data("import-one.invalid".utf8)) == nil)
        let reopened = LibraryStore(directory: root.appendingPathComponent("library"), vault: EncryptedVault(directory: encryptedDirectory, keyStore: keys))
        let second = try reopened.applyBrowserImport(preview, kinds: [.bookmarks, .history])
        #expect(second.totalAdded == 0 && reopened.bookmarks.count == 1 && reopened.history.count == 2)
        #expect(try Data(contentsOf: databaseURL) == originalDatabase)
        #expect(try Data(contentsOf: wal) == originalWAL)
    }

    @Test func firefoxReadsBookmarkTitlesAndEveryVisitWithUnixMicroseconds() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let database = try openDatabase(root.appendingPathComponent("places.sqlite"))
        defer { sqlite3_close(database) }
        try sql(database, "CREATE TABLE moz_places(id INTEGER PRIMARY KEY,url TEXT,title TEXT,hidden INTEGER); CREATE TABLE moz_bookmarks(id INTEGER,type INTEGER,fk INTEGER,title TEXT,dateAdded INTEGER); CREATE TABLE moz_historyvisits(place_id INTEGER,visit_date INTEGER); INSERT INTO moz_places VALUES(1,'https://firefox-fixture.invalid/','Page title',0); INSERT INTO moz_bookmarks VALUES(1,1,1,'Saved title',1700000000000000); INSERT INTO moz_bookmarks VALUES(2,2,NULL,'Folder',1700000000000000); INSERT INTO moz_historyvisits VALUES(1,1700000000000000),(1,1699999940000000);")
        let source = InstalledBrowserImportSource(browserName: "Firefox", profileName: "Fixture", engine: .firefox, directory: root)
        let preview = try await InstalledBrowserImportReader.preview(source: source, now: now)
        #expect(preview.count(.bookmarks) == 1 && preview.count(.history) == 2)
        #expect(preview.entries.first { $0.kind == .bookmarks }?.title == "Saved title")
        #expect(preview.entries.first { $0.kind == .bookmarks }?.date == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func safariReadsBinaryBookmarksAndVisitTitleWithCocoaEpoch() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://safari-fixture.invalid/", "URIDictionary": ["title": "Saved Safari page"], "DateAdded": stamp],
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "file:///private/fixture", "URIDictionary": ["title": "Local file"]]]]
        let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try bytes.write(to: root.appendingPathComponent("Bookmarks.plist"))
        let database = try openDatabase(root.appendingPathComponent("History.db")); defer { sqlite3_close(database) }
        try sql(database, "CREATE TABLE history_items(id INTEGER PRIMARY KEY,url TEXT); CREATE TABLE history_visits(history_item INTEGER,title TEXT,visit_time REAL); INSERT INTO history_items VALUES(1,'https://safari-fixture.invalid/'); INSERT INTO history_visits VALUES(1,'Visit title',721692800.0);")
        let preview = try await InstalledBrowserImportReader.preview(source: .init(browserName: "Safari", profileName: "Default", engine: .safari, directory: root), now: now)
        #expect(preview.count(.bookmarks) == 1 && preview.count(.history) == 1 && preview.skippedCount == 1)
        #expect(preview.entries.first { $0.kind == .history }?.title == "Visit title")
        #expect(preview.entries.allSatisfy { $0.date == stamp })
        #expect(try Data(contentsOf: root.appendingPathComponent("Bookmarks.plist")) == bytes)
    }

    @Test func missingHistoryReturnsBookmarkedDataWithAClearPerKindWarning() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try chromeBookmarks(in: root)
        let preview = try await InstalledBrowserImportReader.preview(source: .init(browserName: "Chrome", profileName: "Fixture", engine: .chromium, directory: root), now: now)
        #expect(preview.count(.bookmarks) == 1 && preview.count(.history) == 0)
        #expect(preview.warnings.contains { $0.hasPrefix("History:") && $0.contains("No saved data") })
        #expect(InstalledBrowserImportError.fileError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)) == .permissionDenied)
        #expect(InstalledBrowserImportError.permissionDenied.localizedDescription.contains("Privacy & Security"))
    }

    @Test func entryAndDatabaseBoundsLimitWorkAndTemporarySnapshotsAreRemoved() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let database = try chromeHistory(root.appendingPathComponent("History")); defer { sqlite3_close(database) }
        let source = InstalledBrowserImportSource(browserName: "Chrome", profileName: "Fixture", engine: .chromium, directory: root)
        let temporaryBefore = temporarySnapshots()
        var limits = BrowserImportLimits(); limits.maximumEntries = 1
        let preview = try await InstalledBrowserImportReader.preview(source: source, kinds: [.history], now: now, limits: limits)
        #expect(preview.entries.count == 1 && preview.warnings.contains { $0.contains("limited") })
        #expect(temporarySnapshots() == temporaryBefore)
        var tinyDatabase = InstalledBrowserDatabaseLimits(); tinyDatabase.maximumBytes = 1
        await #expect(throws: InstalledBrowserImportError.databaseTooLarge) {
            try await InstalledBrowserImportReader.preview(source: source, kinds: [.history], now: now, databaseLimits: tinyDatabase)
        }
        #expect(temporarySnapshots() == temporaryBefore)
    }

    @Test func corruptSQLiteAndCancellationNeverChangeTheSource() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("History"), bytes = Data("not a SQLite database".utf8)
        try bytes.write(to: file)
        let source = InstalledBrowserImportSource(browserName: "Chrome", profileName: "Fixture", engine: .chromium, directory: root)
        await #expect(throws: (any Error).self) { try await InstalledBrowserImportReader.preview(source: source, kinds: [.history], now: now) }
        #expect(try Data(contentsOf: file) == bytes)
        let task = Task { try await InstalledBrowserImportReader.preview(source: source, kinds: [.history], now: now) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Canceled import unexpectedly returned data") }
        catch { #expect(error as? BrowserImportError == .canceled) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func liveSnapshotsSupportLargeSQLitePagesWithoutAssumingFourKilobytes() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("History")
        let database = try openDatabase(file, pageSize: 65_536); defer { sqlite3_close(database) }
        try sql(database, "CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT); CREATE TABLE visits(url INTEGER,visit_time INTEGER); INSERT INTO urls VALUES(1,'https://large-page-fixture.invalid/','Large page'); INSERT INTO visits VALUES(1,13344473600000000);")
        let before = try Data(contentsOf: file)
        let walURL = URL(fileURLWithPath: file.path + "-wal"), walBefore = try Data(contentsOf: walURL)
        var limits = InstalledBrowserDatabaseLimits(); limits.maximumBytes = before.count + walBefore.count
        let preview = try await InstalledBrowserImportReader.preview(source: .init(browserName: "Chrome", profileName: "Large pages", engine: .chromium, directory: root),
            kinds: [.history], now: now, databaseLimits: limits)
        #expect(preview.count(.history) == 1)
        #expect(try Data(contentsOf: file) == before)
        #expect(try Data(contentsOf: walURL) == walBefore)
    }

    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-auto-import-fixture-" + UUID().uuidString) }
    private func chromeBookmarks(in directory: URL) throws -> Data {
        let bytes = Data("{\"roots\":{\"bookmark_bar\":{\"type\":\"folder\",\"children\":[{\"type\":\"url\",\"url\":\"https://import-one.invalid/path\",\"name\":\"Imported page\",\"date_added\":\"13344473600000000\"},{\"type\":\"url\",\"url\":\"https://IMPORT-ONE.invalid/path\",\"name\":\"Duplicate\",\"date_added\":\"13344473600000000\"},{\"type\":\"url\",\"url\":\"javascript:alert(1)\",\"name\":\"Bookmarklet\"}]}}}".utf8)
        try bytes.write(to: directory.appendingPathComponent("Bookmarks")); return bytes
    }
    private func chromeHistory(_ url: URL) throws -> OpaquePointer {
        let database = try openDatabase(url)
        do {
            try sql(database, "CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,hidden INTEGER); CREATE TABLE visits(id INTEGER PRIMARY KEY,url INTEGER,visit_time INTEGER); INSERT INTO urls VALUES(1,'https://import-one.invalid/path','Visited page',0),(2,'javascript:alert(1)','Unsafe',0),(3,'https://hidden-fixture.invalid/','Hidden',1); INSERT INTO visits VALUES(1,1,13344473600000000),(2,1,13344473540000000),(3,2,13344473480000000),(4,3,13344473600000000);")
            return database
        } catch { sqlite3_close(database); throw error }
    }
    private func openDatabase(_ url: URL, pageSize: Int = 4_096) throws -> OpaquePointer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else { throw InstalledBrowserImportError.malformedData }
        try sql(database, "PRAGMA page_size=\(pageSize); PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
        return database
    }
    private func sql(_ database: OpaquePointer, _ statement: String) throws {
        guard sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK else { throw InstalledBrowserImportError.malformedData }
    }
    private func temporarySnapshots() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("Atlas-browser-import-") })
    }
}
