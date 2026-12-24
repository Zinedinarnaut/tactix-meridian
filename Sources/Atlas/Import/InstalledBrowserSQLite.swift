#if os(macOS)
import Foundation
import SQLite3
import Darwin

enum InstalledBrowserImportError: LocalizedError, Equatable {
    case permissionDenied, dataUnavailable, databaseBusy, databaseTooLarge, unsupportedDatabase, malformedData
    var errorDescription: String? {
        switch self {
        case .permissionDenied: "macOS denied access to this browser's saved data. Allow TACTIX Meridian in System Settings → Privacy & Security → Full Disk Access if required, then reopen the browser and try again."
        case .dataUnavailable: "No saved data was found for this browser profile. Open that browser once, then retry."
        case .databaseBusy: "This browser's history is busy. Close the source browser and retry the import."
        case .databaseTooLarge: "This profile exceeds the 512 MB automatic database import limit. Your library has not changed."
        case .unsupportedDatabase: "This browser's saved-data format is not supported by this version of TACTIX Meridian."
        case .malformedData: "This browser's saved data could not be read completely. Close the source browser and retry."
        }
    }
    static func fileError(_ error: Error) -> Self {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain {
            if [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) { return .permissionDenied }
            if error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError { return .dataUnavailable }
        }
        if error.domain == NSPOSIXErrorDomain {
            if [Int(EACCES), Int(EPERM)].contains(error.code) { return .permissionDenied }
            if error.code == Int(ENOENT) { return .dataUnavailable }
        }
        return .malformedData
    }
}

struct InstalledBrowserDatabaseLimits: Sendable {
    var maximumBytes = 512 * 1_024 * 1_024
    var snapshotTimeout: TimeInterval = 5
}

/// sqlite3_backup reads the committed live database, including its WAL. It does
/// not checkpoint, rename, copy individual journal files, or open the source for writing.
enum InstalledBrowserSQLite {
    static func snapshot<T>(at url: URL, limits: InstalledBrowserDatabaseLimits, body: (OpaquePointer) throws -> T) throws -> T {
        guard url.isFileURL else { throw InstalledBrowserImportError.dataUnavailable }
        guard limits.maximumBytes > 0 else { throw InstalledBrowserImportError.databaseTooLarge }
        guard limits.snapshotTimeout.isFinite, limits.snapshotTimeout > 0 else { throw InstalledBrowserImportError.databaseBusy }
        let fileSize = try checkedFile(url, maximumBytes: limits.maximumBytes)
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let walSize = FileManager.default.fileExists(atPath: wal.path) ? try checkedFile(wal, maximumBytes: limits.maximumBytes) : 0
        guard fileSize <= limits.maximumBytes - walSize else { throw InstalledBrowserImportError.databaseTooLarge }
        // Opening a handle first preserves the OS permission error rather than turning TCC into a generic SQLite error.
        do { let handle = try FileHandle(forReadingFrom: url); try handle.close() }
        catch { throw InstalledBrowserImportError.fileError(error) }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-browser-import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        var source: OpaquePointer?, destination: OpaquePointer?
        defer { if let source { sqlite3_close(source) }; if let destination { sqlite3_close(destination) } }
        guard sqlite3_open_v2(url.path, &source, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let source else { throw InstalledBrowserImportError.malformedData }
        sqlite3_busy_timeout(source, 200)
        guard sqlite3_exec(source, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;", nil, nil, nil) == SQLITE_OK else { throw InstalledBrowserImportError.unsupportedDatabase }
        let pageSize = try pageSize(in: source)
        let target = temporary.appendingPathComponent("snapshot.sqlite")
        guard sqlite3_open_v2(target.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let destination else { throw InstalledBrowserImportError.malformedData }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else { throw InstalledBrowserImportError.databaseBusy }
        var backupFinished = false
        defer { if !backupFinished { sqlite3_backup_finish(backup) } }
        var result = SQLITE_OK
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, limits.snapshotTimeout)
        repeat {
            if Task.isCancelled { throw BrowserImportError.canceled }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw InstalledBrowserImportError.databaseBusy }
            result = sqlite3_backup_step(backup, 128)
            let pages = Int64(sqlite3_backup_pagecount(backup))
            let logicalSize = pages.multipliedReportingOverflow(by: pageSize)
            guard pages >= 0, !logicalSize.overflow, logicalSize.partialValue <= Int64(limits.maximumBytes) else { throw InstalledBrowserImportError.databaseTooLarge }
            // URL resource values may cache an earlier size. Query fresh filesystem attributes while the live source can grow.
            guard let bytes = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value,
                  bytes >= 0 else { throw InstalledBrowserImportError.malformedData }
            guard bytes <= Int64(limits.maximumBytes) else { throw InstalledBrowserImportError.databaseTooLarge }
            if result == SQLITE_BUSY || result == SQLITE_LOCKED { sqlite3_sleep(20) }
        } while result == SQLITE_OK || result == SQLITE_BUSY || result == SQLITE_LOCKED
        let finished = sqlite3_backup_finish(backup)
        backupFinished = true
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw InstalledBrowserImportError.malformedData }
        guard sqlite3_exec(destination, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;", nil, nil, nil) == SQLITE_OK else { throw InstalledBrowserImportError.unsupportedDatabase }
        sqlite3_limit(destination, SQLITE_LIMIT_LENGTH, 256 * 1_024)
        return try body(destination)
    }
    private static func pageSize(in database: OpaquePointer) throws -> Int64 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA page_size", -1, &statement, nil) == SQLITE_OK, let statement else { throw InstalledBrowserImportError.malformedData }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw InstalledBrowserImportError.malformedData }
        let size = sqlite3_column_int64(statement, 0)
        guard (512...65_536).contains(size), size.nonzeroBitCount == 1 else { throw InstalledBrowserImportError.malformedData }
        return size
    }
    static func checkedFile(_ url: URL, maximumBytes: Int) throws -> Int {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw InstalledBrowserImportError.dataUnavailable }
            guard let count = values.fileSize, count <= maximumBytes else { throw InstalledBrowserImportError.databaseTooLarge }
            return count
        } catch let error as InstalledBrowserImportError { throw error }
        catch { throw InstalledBrowserImportError.fileError(error) }
    }
    static func hasColumn(_ name: String, table: String, in database: OpaquePointer) -> Bool {
        // Both identifiers are call-site constants, never browser data.
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1), String(cString: text) == name { return true }
        }
        return false
    }
}
#endif
