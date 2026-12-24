#if os(macOS)
import Foundation
import SQLite3

enum InstalledBrowserImportReader {
    static func preview(source: InstalledBrowserImportSource, kinds: Set<BrowserImportKind> = [.bookmarks, .history],
                        now: Date = Date(), limits: BrowserImportLimits = .init(),
                        databaseLimits: InstalledBrowserDatabaseLimits = .init()) async throws -> BrowserImportPreview {
        let worker = Task.detached(priority: .userInitiated) {
            try read(source: source, kinds: kinds, now: now, limits: limits, databaseLimits: databaseLimits)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
    private static func read(source: InstalledBrowserImportSource, kinds: Set<BrowserImportKind>, now: Date,
                             limits: BrowserImportLimits, databaseLimits: InstalledBrowserDatabaseLimits) throws -> BrowserImportPreview {
        guard !kinds.isEmpty, kinds.isSubset(of: source.availableKinds), limits.maximumEntries > 0,
              limits.maximumEntries <= 100_000 else { throw BrowserImportError.unsupportedFormat }
        var results: [BrowserImportPreview] = [], failures: [Error] = [], warnings: [String] = []
        func attempt(_ kind: BrowserImportKind, _ operation: () throws -> BrowserImportPreview) {
            guard kinds.contains(kind) else { return }
            do { try checkCancellation(); results.append(try operation()) }
            catch { failures.append(error); warnings.append(kind.title + ": " + error.localizedDescription) }
        }
        switch source.engine {
        case .chromium:
            attempt(.bookmarks) { try chromiumBookmarks(readFile(source.bookmarksURL, limits: limits), now: now, limits: limits) }
            attempt(.history) {
                try InstalledBrowserSQLite.snapshot(at: source.historyURL, limits: databaseLimits) { database in
                    let title = InstalledBrowserSQLite.hasColumn("title", table: "urls", in: database) ? "u.title" : "NULL"
                    let visible = InstalledBrowserSQLite.hasColumn("hidden", table: "urls", in: database) ? "WHERE u.hidden = 0" : ""
                    return try rows(database, sql: "SELECT u.url, \(title), v.visit_time FROM visits v JOIN urls u ON u.id=v.url \(visible) ORDER BY v.visit_time DESC", kind: .history,
                        epoch: .windowsMicroseconds, now: now, limits: limits)
                }
            }
        case .safari:
            attempt(.bookmarks) { try safariBookmarks(readFile(source.bookmarksURL, limits: limits), now: now, limits: limits) }
            attempt(.history) {
                try InstalledBrowserSQLite.snapshot(at: source.historyURL, limits: databaseLimits) { database in
                    let title = InstalledBrowserSQLite.hasColumn("title", table: "history_visits", in: database) ? "v.title" :
                        InstalledBrowserSQLite.hasColumn("title", table: "history_items", in: database) ? "i.title" : "NULL"
                    return try rows(database, sql: "SELECT i.url, \(title), v.visit_time FROM history_visits v JOIN history_items i ON i.id=v.history_item ORDER BY v.visit_time DESC", kind: .history,
                        epoch: .cocoaSeconds, now: now, limits: limits)
                }
            }
            if source.bookmarksFile != nil { warnings.append("Safari bookmarks are shared between its profiles. Their folders will be imported as saved sites.") }
        case .firefox:
            do {
                try InstalledBrowserSQLite.snapshot(at: source.historyURL, limits: databaseLimits) { database in
                    attempt(.bookmarks) {
                        try rows(database, sql: "SELECT p.url, COALESCE(b.title,p.title), b.dateAdded FROM moz_bookmarks b JOIN moz_places p ON p.id=b.fk WHERE b.type=1 ORDER BY b.dateAdded DESC", kind: .bookmarks,
                            epoch: .unixMicroseconds, now: now, limits: limits)
                    }
                    attempt(.history) {
                        let visible = InstalledBrowserSQLite.hasColumn("hidden", table: "moz_places", in: database) ? "WHERE p.hidden = 0" : ""
                        return try rows(database, sql: "SELECT p.url,p.title,v.visit_date FROM moz_historyvisits v JOIN moz_places p ON p.id=v.place_id \(visible) ORDER BY v.visit_date DESC", kind: .history,
                            epoch: .unixMicroseconds, now: now, limits: limits)
                    }
                }
            } catch { failures.append(error) }
        }
        try checkCancellation()
        guard !results.isEmpty else { throw failures.first ?? InstalledBrowserImportError.dataUnavailable }
        var result = BrowserImportPreview.combining(results)
        if result.entries.count > limits.maximumEntries {
            result.entries = Array(result.entries.prefix(limits.maximumEntries))
            warnings.append("Only the first \(limits.maximumEntries.formatted()) bookmark and history records were read.")
        }
        result.sourceDescription = source.label
        result.warnings = Array(Set(result.warnings + warnings)).sorted()
        return result
    }

    private enum Epoch {
        case windowsMicroseconds, unixMicroseconds, cocoaSeconds
        func date(_ value: Double, now: Date) -> Date? {
            let seconds: Double
            switch self {
            case .windowsMicroseconds: seconds = value / 1_000_000 - 11_644_473_600
            case .unixMicroseconds: seconds = value / 1_000_000
            case .cocoaSeconds: seconds = value + 978_307_200
            }
            let date = Date(timeIntervalSince1970: seconds)
            return BrowserImportValidation.validDate(date, now: now) ? date : nil
        }
    }
    private static func rows(_ database: OpaquePointer, sql: String, kind: BrowserImportKind, epoch: Epoch,
                             now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql + " LIMIT \(limits.maximumEntries + 1)", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw InstalledBrowserImportError.unsupportedDatabase }
        defer { sqlite3_finalize(statement) }
        var entries: [BrowserImportEntry] = [], skipped = 0, examined = 0, textBytes = 0
        var truncated = false, inferredDate = false
        while true {
            try checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw InstalledBrowserImportError.malformedData }
            guard examined < limits.maximumEntries else { truncated = true; break }
            examined += 1
            guard let raw = text(statement, column: 0, maximumBytes: limits.maximumURLBytes),
                  let url = BrowserImportValidation.normalizedURL(raw, limit: limits.maximumURLBytes) else { skipped += 1; continue }
            let rawTitle = text(statement, column: 1, maximumBytes: min(limits.maximumFieldBytes, limits.maximumTitleScalars * 4))
            if sqlite3_column_type(statement, 1) != SQLITE_NULL && rawTitle == nil { skipped += 1; continue }
            guard let title = BrowserImportValidation.title(rawTitle, url: url, limit: limits.maximumTitleScalars) else { skipped += 1; continue }
            let type = sqlite3_column_type(statement, 2)
            let date = [SQLITE_INTEGER, SQLITE_FLOAT].contains(type) ? epoch.date(sqlite3_column_double(statement, 2), now: now) : nil
            guard date != nil || kind == .bookmarks else { skipped += 1; continue }
            if date == nil { inferredDate = true }
            textBytes += url.utf8.count + title.utf8.count
            guard textBytes <= limits.maximumBytes else { truncated = true; break }
            entries.append(.init(kind: kind, url: url, title: title, date: date ?? now))
        }
        let unique = BrowserImportValidation.unique(entries)
        var warnings: [String] = kind == .bookmarks ? ["Bookmark folders will be flattened into your saved sites."] : []
        if truncated { warnings.append("The import was limited to \(limits.maximumEntries.formatted()) recent records and 32 MB of text.") }
        if inferredDate { warnings.append("Bookmarks without a saved date use the import date.") }
        return .init(entries: unique.entries, skippedCount: skipped, duplicateCount: unique.duplicates, warnings: warnings)
    }
    private static func text(_ statement: OpaquePointer, column: Int32, maximumBytes: Int) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT else { return nil }
        let size = Int(sqlite3_column_bytes(statement, column))
        guard size >= 0, size <= maximumBytes, let value = sqlite3_column_text(statement, column) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: value, count: size), encoding: .utf8)
    }
    private static func readFile(_ url: URL, limits: BrowserImportLimits) throws -> Data {
        guard url.isFileURL else { throw InstalledBrowserImportError.dataUnavailable }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw InstalledBrowserImportError.dataUnavailable }
            guard let size = values.fileSize, size <= limits.maximumBytes else { throw BrowserImportError.fileTooLarge }
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            let data = try handle.read(upToCount: limits.maximumBytes + 1) ?? Data()
            guard data.count <= limits.maximumBytes else { throw BrowserImportError.fileTooLarge }
            return data
        } catch let error as BrowserImportError { throw error }
        catch let error as InstalledBrowserImportError { throw error }
        catch { throw InstalledBrowserImportError.fileError(error) }
    }
    private static func chromiumBookmarks(_ data: Data, now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        var depth = 0, quoted = false, escaped = false
        for byte in data {
            if quoted { if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { quoted = false }; continue }
            if byte == 34 { quoted = true }
            else if byte == 123 || byte == 91 { depth += 1; guard depth <= 64 else { throw InstalledBrowserImportError.malformedData } }
            else if byte == 125 || byte == 93 { depth -= 1 }
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = object["roots"] as? [String: Any] else { throw InstalledBrowserImportError.malformedData }
        return try bookmarkTree(Array(roots.values), childrenKey: "children", urlKey: "url", now: now, limits: limits) { node, url in
            let title = node["name"] as? String
            let stamp = BrowserImportParser.integer(node["date_added"])
            let date = stamp.flatMap { Epoch.windowsMicroseconds.date(Double($0), now: now) }
            return (title, date)
        }
    }
    private static func safariBookmarks(_ data: Data, now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        guard let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { throw InstalledBrowserImportError.malformedData }
        return try bookmarkTree([object], childrenKey: "Children", urlKey: "URLString", now: now, limits: limits) { node, _ in
            let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? node["Title"] as? String
            let readingList = node["ReadingList"] as? [String: Any]
            let date = (node["DateAdded"] as? Date) ?? (readingList?["DateAdded"] as? Date)
            return (title, date.flatMap { BrowserImportValidation.validDate($0, now: now) ? $0 : nil })
        }
    }
    private static func bookmarkTree(_ roots: [Any], childrenKey: String, urlKey: String, now: Date, limits: BrowserImportLimits,
                                     details: ([String: Any], String) -> (String?, Date?)) throws -> BrowserImportPreview {
        var stack = roots.map { ($0, 0) }, entries: [BrowserImportEntry] = [], skipped = 0, visited = 0, inferredDates = false, folders = false
        while let (value, depth) = stack.popLast() {
            try checkCancellation()
            visited += 1
            guard visited <= limits.maximumEntries * 4, depth <= 64 else { throw BrowserImportError.tooManyEntries }
            guard let node = value as? [String: Any] else { skipped += 1; continue }
            if let children = node[childrenKey] as? [Any] {
                folders = true
                guard children.count <= limits.maximumEntries * 4 else { throw BrowserImportError.tooManyEntries }
                for child in children.reversed() { stack.append((child, depth + 1)) }
            }
            guard let raw = node[urlKey] as? String else { continue }
            guard entries.count + skipped < limits.maximumEntries else { throw BrowserImportError.tooManyEntries }
            guard let url = BrowserImportValidation.normalizedURL(raw, limit: limits.maximumURLBytes) else { skipped += 1; continue }
            let (rawTitle, saved) = details(node, url)
            guard let title = BrowserImportValidation.title(rawTitle, url: url, limit: limits.maximumTitleScalars) else { skipped += 1; continue }
            if saved == nil { inferredDates = true }
            entries.append(.init(kind: .bookmarks, url: url, title: title, date: saved ?? now))
        }
        let unique = BrowserImportValidation.unique(entries)
        var warnings: [String] = []
        if folders { warnings.append("Bookmark folders will be flattened into your saved sites.") }
        if inferredDates { warnings.append("Bookmarks without a saved date use the import date.") }
        return .init(entries: unique.entries, skippedCount: skipped, duplicateCount: unique.duplicates, warnings: warnings)
    }
    private static func checkCancellation() throws { if Task.isCancelled { throw BrowserImportError.canceled } }
}
#endif
