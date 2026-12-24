import Foundation
import Testing
#if canImport(Atlas)
@testable import Atlas
#else
@testable import VaultHarness
#endif

@Suite("Encrypted library migration", .serialized)
@MainActor
struct LibraryVaultTests {
    @Test func allLegacyLibraryDataMigratesWithoutLosingIdentityOrVisibility() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-library-migration-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: keys)
        let bookmark = LibraryEntry(title: "Fixture bookmark", url: "https://fixture.test/")
        let visit = LibraryEntry(title: "Fixture visit", url: "https://history.test/")
        let tab = SavedTab(id: UUID(), url: bookmark.url, title: bookmark.title, isPinned: true)
        let session = BrowserSession(tabs: [tab], selection: tab.id)
        try JSONEncoder().encode([bookmark]).write(to: directory.appendingPathComponent("bookmarks.json"))
        try JSONEncoder().encode([visit]).write(to: directory.appendingPathComponent("history.json"))
        try JSONEncoder().encode(["Blocked.Test."]).write(to: directory.appendingPathComponent("visibility.json"))
        try JSONEncoder().encode(session).write(to: directory.appendingPathComponent("session.json"))
        let library = LibraryStore(directory: directory, vault: vault)
        #expect(library.storageAvailable)
        #expect(library.storageError == nil)
        #expect(library.bookmarks.first?.id == bookmark.id)
        #expect(library.history.first?.id == visit.id)
        #expect(!library.canRead("https://sub.blocked.test/"))
        #expect(library.restoreSession()?.selection == tab.id)
        #expect(library.restoreSession()?.tabs.first?.isPinned == true)
        for file in ["bookmarks.json", "history.json", "visibility.json", "session.json"] {
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path))
        }
        #expect(keys.creationCount == 1)
        let reopened = LibraryStore(directory: directory, vault: EncryptedVault(directory: vault.directory, keyStore: keys))
        #expect(reopened.bookmarks.first?.id == bookmark.id)
        #expect(reopened.history.first?.id == visit.id)
    }

    @Test func lockedLibraryDoesNotOverwriteRecordsWithEmptyDefaults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-library-locked-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: keys)
        let original = LibraryStore(directory: directory, vault: vault)
        original.toggleBookmark(title: "Keep this", url: "https://fixture.test/")
        original.record(title: "Keep this visit", url: "https://history.test/")
        original.setVisibility(host: "private.test", allowed: false)
        let bookmarkURL = try vault.recordURL(for: "library-sites-v1")
        let before = try Data(contentsOf: bookmarkURL)
        keys.isLocked = true
        let lockedVault = EncryptedVault(directory: vault.directory, keyStore: keys)
        let locked = LibraryStore(directory: directory, vault: lockedVault)
        #expect(!locked.storageAvailable)
        #expect(locked.isStorageLocked)
        #expect(locked.storageError != nil)
        #expect(!locked.canRead("https://fixture.test/"))
        locked.clearHistory()
        locked.toggleBookmark(title: "Cannot overwrite", url: "https://replacement.test/")
        locked.setVisibility(host: "private.test", allowed: true)
        locked.saveSession(BrowserSession(tabs: [], selection: nil))
        #expect(try Data(contentsOf: bookmarkURL) == before)
        #expect(keys.creationCount == 1)
        keys.isLocked = false
        try await lockedVault.unlock()
        locked.reload()
        #expect(locked.storageAvailable)
        #expect(locked.bookmarks.first?.title == "Keep this")
        #expect(locked.history.first?.title == "Keep this visit")
        #expect(!locked.canRead("https://private.test/"))
    }
}
