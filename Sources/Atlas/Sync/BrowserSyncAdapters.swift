import Foundation

#if os(macOS)
@MainActor final class MacBrowserSyncAdapter: BrowserSyncLibrary {
    let library: LibraryStore
    init(library: LibraryStore) { self.library = library }
    var storageAvailable: Bool { library.storageAvailable }
    func syncSnapshot() -> BrowserSyncSnapshot {
        var snapshot = BrowserSyncSnapshot(deletedKeys: library.syncDeletionIntents)
        for entry in library.bookmarks { snapshot.add(.bookmark, payload: .init(title: entry.title, url: entry.url, visitedAt: BrowserSyncWire.timestamp(entry.date))) }
        for entry in library.history { snapshot.add(.history, payload: .init(title: entry.title, url: entry.url, visitedAt: BrowserSyncWire.timestamp(entry.date)), id: entry.id) }
        for tab in library.restoreSession()?.tabs ?? [] {
            snapshot.add(.tab, payload: .init(title: tab.title, url: tab.url, isPinned: tab.isPinned), id: tab.id)
        }
        return snapshot
    }
    func applySync(_ records: [BrowserSyncRecord]) throws { try library.applySyncedRecords(records) }
}
#else
@MainActor final class PhoneBrowserSyncAdapter: BrowserSyncLibrary {
    let library: PhoneLibraryStore
    init(library: PhoneLibraryStore) { self.library = library }
    var storageAvailable: Bool { library.storageAvailable }
    func syncSnapshot() -> BrowserSyncSnapshot {
        var snapshot = BrowserSyncSnapshot(deletedKeys: library.syncDeletionIntents)
        for entry in library.bookmarks { snapshot.add(.bookmark, payload: .init(title: entry.title, url: entry.url, visitedAt: BrowserSyncWire.timestamp(entry.date))) }
        for entry in library.history { snapshot.add(.history, payload: .init(title: entry.title, url: entry.url, visitedAt: BrowserSyncWire.timestamp(entry.date)), id: entry.id) }
        for tab in library.restoreSession()?.tabs ?? [] {
            snapshot.add(.tab, payload: .init(title: tab.title, url: tab.url, isPinned: tab.isPinned), id: tab.id)
        }
        return snapshot
    }
    func applySync(_ records: [BrowserSyncRecord]) throws { try library.applySyncedRecords(records) }
}
#endif
