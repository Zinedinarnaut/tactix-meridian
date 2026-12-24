import Foundation
import Observation

struct PhoneSitesRecord: Codable { var version = 1; var bookmarks: [PhoneLibraryEntry]; var history: [PhoneLibraryEntry]; var deletions: Set<String> }

@MainActor @Observable final class PhoneLibraryStore {
    private(set) var bookmarks: [PhoneLibraryEntry] = []
    private(set) var history: [PhoneLibraryEntry] = []
    private(set) var syncDeletionIntents: Set<String> = []
    private(set) var blockedDomains: Set<String> = []
    private(set) var storageAvailable = false
    private(set) var storageError: String?
    private let vault: EncryptedVault
    private var session: PhoneBrowserSession?
    init(vault: EncryptedVault? = nil) { self.vault = vault ?? .shared; reload() }
    func unlock() async throws { try await vault.unlock(); reload() }
    func reload() {
        do {
            let sites = try vault.read(PhoneSitesRecord.self, key: "phone-sites-v1")
            guard sites == nil || sites?.version == 1 else { throw VaultError.fileAccess }
            let bookmarks = try sites?.bookmarks ?? vault.read([PhoneLibraryEntry].self, key: "phone-bookmarks") ?? []
            let history = try sites?.history ?? vault.read([PhoneLibraryEntry].self, key: "phone-history") ?? []
            let domains = try vault.read(Set<String>.self, key: "phone-context-visibility") ?? []
            let session = try vault.read(PhoneBrowserSession.self, key: "phone-browser-session")
            self.bookmarks = bookmarks; self.history = history; blockedDomains = domains; self.session = session
            syncDeletionIntents = try sites?.deletions ?? vault.read(Set<String>.self, key: "phone-sync-deletions") ?? []
            if sites == nil { try vault.write(PhoneSitesRecord(bookmarks: self.bookmarks, history: self.history, deletions: syncDeletionIntents), key: "phone-sites-v1") }
            storageAvailable = true; storageError = nil
        } catch { failed(error) }
    }
    func isBookmarked(_ url: String) -> Bool { bookmarks.contains { $0.url == url } }
    func toggleBookmark(title: String, url: String) {
        guard storageAvailable, BrowserSyncWire.canonicalURL(url) != nil else { return }
        var updated = bookmarks, intents = syncDeletionIntents
        let key = BrowserSyncWire.key(.bookmark, BrowserSyncWire.siteID(.bookmark, url: url))
        if updated.contains(where: { BrowserSyncWire.canonicalURL($0.url) == BrowserSyncWire.canonicalURL(url) }) {
            updated.removeAll { BrowserSyncWire.canonicalURL($0.url) == BrowserSyncWire.canonicalURL(url) }; intents.insert(key)
        } else { updated.insert(PhoneLibraryEntry(title: title, url: url), at: 0); intents.remove(key) }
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
        else { updated.insert(PhoneLibraryEntry(title: title, url: url), at: 0) }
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
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !host.isEmpty else { return }
        var updated = blockedDomains
        if allowed { updated.remove(host) } else { updated.insert(host) }
        if write(updated, "phone-context-visibility") { blockedDomains = updated }
    }
    func canRead(_ url: String) -> Bool {
        guard storageAvailable, Self.valid(url), let host = URL(string: url)?.host?.lowercased() else { return false }
        return !blockedDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    func saveSession(_ value: PhoneBrowserSession) { if write(value, "phone-browser-session") { session = value } }
    func restoreSession() -> PhoneBrowserSession? { storageAvailable ? session : nil }
    private func commitSites(bookmarks newBookmarks: [PhoneLibraryEntry]? = nil, history newHistory: [PhoneLibraryEntry]? = nil, deletions: Set<String>? = nil) throws {
        guard storageAvailable else { throw VaultError.locked }
        let value = PhoneSitesRecord(bookmarks: newBookmarks ?? bookmarks, history: newHistory ?? history, deletions: deletions ?? syncDeletionIntents)
        // Data and explicit deletion intents are one authenticated atomic record.
        try vault.write(value, key: "phone-sites-v1")
        bookmarks = value.bookmarks; history = value.history; syncDeletionIntents = value.deletions
        NotificationCenter.default.post(name: .atlasLibraryChanged, object: nil)
    }
    private func commitSitesSafely(bookmarks: [PhoneLibraryEntry]? = nil, history: [PhoneLibraryEntry]? = nil, deletions: Set<String>? = nil) {
        do { try commitSites(bookmarks: bookmarks, history: history, deletions: deletions) }
        catch { failed(error) }
    }
    func applyBrowserImport(_ preview: BrowserImportPreview, kinds: Set<BrowserImportKind>) throws -> BrowserImportReceipt {
        guard storageAvailable else { throw VaultError.locked }
        let plan = BrowserImportMerge.plan(preview, kinds: kinds,
            existingBookmarks: bookmarks.map { BrowserImportEntry(id: $0.id, kind: .bookmarks, url: $0.url, title: $0.title, date: $0.date) },
            existingHistory: history.map { BrowserImportEntry(id: $0.id, kind: .history, url: $0.url, title: $0.title, date: $0.date) })
        let newBookmarks = plan.bookmarks.map { PhoneLibraryEntry(id: $0.id, title: $0.title, url: $0.url, date: $0.date) }
        let newHistory = plan.history.map { PhoneLibraryEntry(id: $0.id, title: $0.title, url: $0.url, date: $0.date) }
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
        var updatedBookmarks = bookmarks, updatedHistory = history, intents = syncDeletionIntents
        for record in records where record.kind != .tab {
            var entries = record.kind == .bookmark ? updatedBookmarks : updatedHistory
            func matches(_ entry: PhoneLibraryEntry) -> Bool {
                record.kind == .history ? entry.id == record.id
                    : BrowserSyncWire.siteID(.bookmark, url: entry.url) == record.id || entry.id == record.id
            }
            let oldID = entries.first(where: matches)?.id
            entries.removeAll(where: matches)
            if !record.deleted, let payload = record.payload {
                try payload.validate()
                if record.kind == .bookmark { entries.removeAll { BrowserSyncWire.canonicalURL($0.url) == payload.url } }
                entries.insert(PhoneLibraryEntry(id: oldID ?? record.id, title: payload.title, url: payload.url,
                    date: BrowserSyncWire.date(payload.visitedAt) ?? BrowserSyncWire.date(record.updatedAt) ?? Date()), at: 0)
            }
            if record.deleted { intents.remove(record.key) }
            if record.kind == .bookmark { updatedBookmarks = entries }
            else { updatedHistory = Array(entries.sorted { $0.date > $1.date }.prefix(3000)) }
        }
        do { try commitSites(bookmarks: updatedBookmarks, history: updatedHistory, deletions: intents) }
        catch { failed(error); throw error }
    }

    private func write<T: Encodable>(_ value: T, _ key: String) -> Bool {
        guard storageAvailable else { return false }
        do { try vault.write(value, key: key); NotificationCenter.default.post(name: .atlasLibraryChanged, object: nil); return true } catch { failed(error); return false }
    }
    private func failed(_ error: Error) { storageAvailable = false; storageError = error.localizedDescription }
    private static func valid(_ value: String) -> Bool {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return false }
        return url.user == nil && url.password == nil
    }
}
