import Foundation
import Observation

struct LibrarySitesRecord: Codable { var version = 1; var bookmarks: [LibraryEntry]; var history: [LibraryEntry]; var deletions: Set<String> }

@MainActor @Observable final class LibraryStore {
    static let shared = LibraryStore()
    private(set) var bookmarks: [LibraryEntry] = [] { didSet { bookmarkIndex = nil } }
    private(set) var history: [LibraryEntry] = [] { didSet { historyFilter = nil } }
    @ObservationIgnored private var bookmarkIndex: BookmarkIndex?
    @ObservationIgnored private var historyFilter: SearchPrefilter?
    private(set) var syncDeletionIntents: Set<String> = []
    private(set) var blockedDomains: Set<String> = []
    private(set) var storageError: String?
    private(set) var isStorageLocked = false
    private(set) var storageAvailable = false
    private let directory: URL
    private let vault: EncryptedVault
    private var session: BrowserSession?
    #if ATLAS_RUST_DOT
    @ObservationIgnored private var sessionRecord: Data?
    @ObservationIgnored private var sessionBaselineLoaded = false
    #endif

    init(directory: URL? = nil, vault: EncryptedVault? = nil) {
        let location = directory ?? EncryptedVault.applicationDirectory
        self.directory = location
        self.vault = vault ?? (directory == nil ? .shared : EncryptedVault(directory: location.appendingPathComponent("Encrypted", isDirectory: true)))
        reload()
    }

    /// Call after the shared vault's explicit asynchronous unlock succeeds.
    func reload() {
        do {
            let sites = try vault.read(LibrarySitesRecord.self, key: "library-sites-v1")
            guard sites == nil || sites?.version == 1 else { throw VaultError.fileAccess }
            let loadedBookmarks = try sites?.bookmarks ?? vault.readMigrating([LibraryEntry].self, key: "library-bookmarks", legacyURL: directory.appendingPathComponent("bookmarks.json")) ?? []
            let loadedHistory = try sites?.history ?? vault.readMigrating([LibraryEntry].self, key: "library-history", legacyURL: directory.appendingPathComponent("history.json")) ?? []
            let loadedVisibility = try vault.readMigrating([String].self, key: "library-visibility", legacyURL: directory.appendingPathComponent("visibility.json")) ?? []
            #if ATLAS_RUST_DOT
            let (loadedSession, baseline) = try vault.readSession(legacyURL: directory.appendingPathComponent("session.json"))
            // Retry and opening another window both reload the library. Updating
            // a live window's baseline here would let its stale tabs overwrite a
            // competing save on the next edit or quit. Absence is a baseline too.
            guard !sessionBaselineLoaded || baseline == sessionRecord || !BrowserStore.hasLiveSession(in: self) else {
                throw VaultError.verificationFailed
            }
            #else
            let loadedSession = try vault.readMigrating(BrowserSession.self, key: "browser-session", legacyURL: directory.appendingPathComponent("session.json"))
            #endif
            bookmarks = loadedBookmarks
            history = loadedHistory
            blockedDomains = Set(loadedVisibility.map(Self.normalizedHost).filter { !$0.isEmpty })
            session = loadedSession
            syncDeletionIntents = try sites?.deletions ?? vault.read(Set<String>.self, key: "library-sync-deletions") ?? []
            if sites == nil { try vault.write(LibrarySitesRecord(bookmarks: self.bookmarks, history: self.history, deletions: syncDeletionIntents), key: "library-sites-v1") }
            #if ATLAS_RUST_DOT
            sessionRecord = baseline
            sessionBaselineLoaded = true
            #endif
            storageAvailable = true
            storageError = nil
            isStorageLocked = false
        } catch { failed(error) }
    }

    private var indexedBookmarks: BookmarkIndex {
        // Register the observation even when this profile already has a cache.
        let snapshot = bookmarks
        if let bookmarkIndex { return bookmarkIndex }
        let index = BookmarkIndex(snapshot)
        bookmarkIndex = index
        return index
    }

    func sidebarSites(history useHistory: Bool, query: String) -> [LibraryEntry] {
        guard storageAvailable else { return [] }
        if !useHistory { return indexedBookmarks.sidebar(query) }
        let sites = history
        guard !query.isEmpty else { return Array(sites.prefix(300)) }
        let filter: SearchPrefilter
        if let cached = historyFilter {
            filter = cached
        } else {
            filter = SearchPrefilter(sites) { $0.title + $0.url }
            historyFilter = filter
        }
        return filter.firstMatches(in: sites, containing: query, limit: 300) {
            ($0.title + $0.url).localizedCaseInsensitiveContains(query)
        }
    }

    func isBookmarked(_ url: String) -> Bool { storageAvailable && indexedBookmarks.contains(url) }

    func paletteBookmarks(_ query: String, limit: Int) -> [LibraryEntry] {
        storageAvailable ? indexedBookmarks.palette(query, limit: limit) : []
    }
    func toggleBookmark(title: String, url: String) {
        guard storageAvailable, BrowserSyncWire.canonicalURL(url) != nil else { return }
        var updated = bookmarks, intents = syncDeletionIntents
        let key = BrowserSyncWire.key(.bookmark, BrowserSyncWire.siteID(.bookmark, url: url))
        if updated.contains(where: { BrowserSyncWire.canonicalURL($0.url) == BrowserSyncWire.canonicalURL(url) }) {
            updated.removeAll { BrowserSyncWire.canonicalURL($0.url) == BrowserSyncWire.canonicalURL(url) }; intents.insert(key)
        } else { updated.insert(LibraryEntry(title: title, url: url), at: 0); intents.remove(key) }
        commitSitesSafely(bookmarks: updated, deletions: intents)
    }
    func removeBookmark(_ id: UUID) {
        guard let entry = bookmarks.first(where: { $0.id == id }) else { return }
        var intents = syncDeletionIntents; intents.insert(BrowserSyncWire.key(.bookmark, BrowserSyncWire.siteID(.bookmark, url: entry.url)))
        commitSitesSafely(bookmarks: bookmarks.filter { $0.id != id }, deletions: intents)
    }
    func record(title: String, url: String) {
        guard storageAvailable, BrowserSyncWire.canonicalURL(url) != nil, !title.isEmpty else { return }
        var updated = history
        if updated.first?.url == url { updated[0].title = title; updated[0].date = Date() }
        else { updated.insert(LibraryEntry(title: title, url: url), at: 0) }
        if updated.count > 3000 { updated = Array(updated.prefix(3000)) }
        commitSitesSafely(history: updated)
    }
    func clearHistory() {
        var intents = syncDeletionIntents
        intents.formUnion(history.map { BrowserSyncWire.key(.history, $0.id) })
        commitSitesSafely(history: [], deletions: intents)
    }
    func removeHistory(_ id: UUID) {
        guard history.contains(where: { $0.id == id }) else { return }
        var intents = syncDeletionIntents; intents.insert(BrowserSyncWire.key(.history, id))
        commitSitesSafely(history: history.filter { $0.id != id }, deletions: intents)
    }
    func setVisibility(host: String, allowed: Bool) {
        let host = Self.normalizedHost(host)
        guard storageAvailable, !host.isEmpty else { return }
        var updated = blockedDomains
        if allowed { updated.remove(host) } else { updated.insert(host) }
        if write(Array(updated).sorted(), key: "library-visibility") { blockedDomains = updated }
    }
    func canRead(_ url: String) -> Bool {
        guard storageAvailable, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parsed.host else { return false }
        let normalized = Self.normalizedHost(host)
        return !blockedDomains.contains { normalized == $0 || normalized.hasSuffix("." + $0) }
    }
    @discardableResult func saveSession(_ value: BrowserSession) -> Bool {
        guard storageAvailable else { return false }
        do {
            #if ATLAS_RUST_DOT
            sessionRecord = try vault.writeSession(value, previous: sessionRecord)
            #else
            try vault.write(value, key: "browser-session")
            #endif
            session = value
            NotificationCenter.default.post(name: .atlasLibraryChanged, object: nil)
            return true
        } catch {
            failed(error)
            return false
        }
    }
    func restoreSession() -> BrowserSession? { storageAvailable ? session : nil }
    func importBookmarks(from url: URL) throws {
        let data = try BrowserImportFileReader.read(url)
        let preview = try BrowserImportParser.parse(data, filename: url.lastPathComponent)
        _ = try applyBrowserImport(preview, kinds: [.bookmarks])
    }
    func exportBookmarks(to url: URL) throws {
        guard storageAvailable else { throw isStorageLocked ? VaultError.locked : VaultError.fileAccess }
        func escape(_ string: String) -> String { string.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        let links = bookmarks.map { "<DT><A HREF=\"\(escape($0.url))\">\(escape($0.title))</A>" }.joined(separator: "\n")
        try "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n\(links)\n</DL><p>".write(to: url, atomically: true, encoding: .utf8)
    }

    private func commitSites(bookmarks newBookmarks: [LibraryEntry]? = nil, history newHistory: [LibraryEntry]? = nil, deletions: Set<String>? = nil) throws {
        guard storageAvailable else { throw VaultError.locked }
        let value = LibrarySitesRecord(bookmarks: newBookmarks ?? bookmarks, history: newHistory ?? history, deletions: deletions ?? syncDeletionIntents)
        // Data and explicit deletion intents are one authenticated atomic record.
        try vault.write(value, key: "library-sites-v1")
        // Recording a page visit must not rebuild the bookmark indexes.
        if let newBookmarks, newBookmarks != bookmarks { bookmarks = newBookmarks }
        history = value.history; syncDeletionIntents = value.deletions
        NotificationCenter.default.post(name: .atlasLibraryChanged, object: nil)
    }
    private func commitSitesSafely(bookmarks: [LibraryEntry]? = nil, history: [LibraryEntry]? = nil, deletions: Set<String>? = nil) {
        do { try commitSites(bookmarks: bookmarks, history: history, deletions: deletions) }
        catch { failed(error) }
    }
    func applyBrowserImport(_ preview: BrowserImportPreview, kinds: Set<BrowserImportKind>) throws -> BrowserImportReceipt {
        guard storageAvailable else { throw VaultError.locked }
        let plan = BrowserImportMerge.plan(preview, kinds: kinds,
            existingBookmarks: bookmarks.map { BrowserImportEntry(id: $0.id, kind: .bookmarks, url: $0.url, title: $0.title, date: $0.date) },
            existingHistory: history.map { BrowserImportEntry(id: $0.id, kind: .history, url: $0.url, title: $0.title, date: $0.date) })
        let newBookmarks = plan.bookmarks.map { LibraryEntry(id: $0.id, title: $0.title, url: $0.url, date: $0.date) }
        let newHistory = plan.history.map { LibraryEntry(id: $0.id, title: $0.title, url: $0.url, date: $0.date) }
        var intents = syncDeletionIntents
        for entry in preview.entries where kinds.contains(entry.kind) {
            let kind: BrowserSyncKind = entry.kind == .bookmarks ? .bookmark : .history
            let id = kind == .bookmark ? BrowserSyncWire.siteID(kind, url: entry.url) : entry.id
            intents.remove(BrowserSyncWire.key(kind, id))
        }
        do { try commitSites(bookmarks: newBookmarks, history: newHistory, deletions: intents); return plan.receipt }
        catch { failed(error); throw error }
    }
    func applySyncedRecords(_ records: [BrowserSyncRecord]) throws {
        guard storageAvailable else { throw VaultError.locked }
        guard !records.isEmpty else { return }
        var updatedBookmarks = bookmarks, intents = syncDeletionIntents
        var visitChanges: [VisitMergeCore.Change] = []
        for record in records where record.kind != .tab {
            if record.deleted { intents.remove(record.key) }
            if record.kind == .history {
                if !record.deleted, let payload = record.payload {
                    try payload.validate()
                    let date = BrowserSyncWire.date(payload.visitedAt) ?? BrowserSyncWire.date(record.updatedAt) ?? Date()
                    visitChanges.append(.upsert(LibraryEntry(id: record.id, title: payload.title, url: payload.url, date: date)))
                } else {
                    visitChanges.append(.remove(record.id))
                }
                continue
            }
            func matches(_ entry: LibraryEntry) -> Bool {
                BrowserSyncWire.siteID(.bookmark, url: entry.url) == record.id || entry.id == record.id
            }
            let oldID = updatedBookmarks.first(where: matches)?.id
            updatedBookmarks.removeAll(where: matches)
            if !record.deleted, let payload = record.payload {
                try payload.validate()
                updatedBookmarks.removeAll { BrowserSyncWire.canonicalURL($0.url) == payload.url }
                updatedBookmarks.insert(LibraryEntry(id: oldID ?? record.id, title: payload.title, url: payload.url,
                    date: BrowserSyncWire.date(payload.visitedAt) ?? BrowserSyncWire.date(record.updatedAt) ?? Date()), at: 0)
            }
        }
        let updatedHistory = VisitMergeCore.merge(history, changes: visitChanges)
        do { try commitSites(bookmarks: updatedBookmarks, history: updatedHistory, deletions: intents) }
        catch { failed(error); throw error }
    }

    private func write<T: Encodable>(_ value: T, key: String) -> Bool {
        guard storageAvailable else { return false }
        do { try vault.write(value, key: key); NotificationCenter.default.post(name: .atlasLibraryChanged, object: nil); return true }
        catch { failed(error); return false }
    }
    private func failed(_ error: Error) {
        historyFilter = nil
        bookmarkIndex = nil
        storageAvailable = false
        isStorageLocked = (error as? VaultError) == .locked
        storageError = (error as? VaultError)?.localizedDescription ?? VaultError.fileAccess.localizedDescription
    }
    private static func normalizedHost(_ host: String) -> String {
        host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    private static func decodeHTMLEntities(_ string: String) -> String {
        let regex = try! NSRegularExpression(pattern: #"&(?:amp|quot|apos|lt|gt|#\d+|#x[0-9a-f]+);"#, options: .caseInsensitive)
        let output = NSMutableString(string: string)
        let ns = string as NSString
        let named = ["&amp;": "&", "&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">"]
        for match in regex.matches(in: string, range: NSRange(location: 0, length: ns.length)).reversed() {
            let entity = ns.substring(with: match.range).lowercased()
            var replacement = named[entity]
            if replacement == nil {
                let hex = entity.hasPrefix("&#x")
                let digits = entity.dropFirst(hex ? 3 : 2).dropLast()
                if let code = UInt32(digits, radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) { replacement = String(scalar) }
            }
            if let replacement { output.replaceCharacters(in: match.range, with: replacement) }
        }
        return output as String
    }
}
