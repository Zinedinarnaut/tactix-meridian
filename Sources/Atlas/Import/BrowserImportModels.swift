import Foundation

enum BrowserImportKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case bookmarks, history
    var id: Self { self }
    var title: String { self == .bookmarks ? "Bookmarks" : "History" }
}

struct BrowserImportEntry: Identifiable, Equatable, Sendable {
    var id: UUID
    var kind: BrowserImportKind
    var url: String
    var title: String
    var date: Date
    init(id: UUID = UUID(), kind: BrowserImportKind, url: String, title: String, date: Date) {
        self.id = id; self.kind = kind; self.url = url; self.title = title; self.date = date
    }
}

struct BrowserImportPreview: Sendable {
    var entries: [BrowserImportEntry]
    var skippedCount: Int
    var duplicateCount: Int
    var sourceDescription: String
    var warnings: [String]
    init(entries: [BrowserImportEntry], skippedCount: Int = 0, duplicateCount: Int = 0,
         sourceDescription: String = "Browser export", warnings: [String] = []) {
        self.entries = entries; self.skippedCount = skippedCount; self.duplicateCount = duplicateCount
        self.sourceDescription = sourceDescription; self.warnings = warnings
    }
    var kinds: Set<BrowserImportKind> { Set(entries.map(\.kind)) }
    func count(_ kind: BrowserImportKind) -> Int { entries.filter { $0.kind == kind }.count }
    static func combining(_ previews: [Self]) -> Self {
        let unique = BrowserImportValidation.unique(previews.flatMap(\.entries))
        return Self(entries: unique.entries, skippedCount: previews.reduce(0) { $0 + $1.skippedCount },
            duplicateCount: unique.duplicates + previews.reduce(0) { $0 + $1.duplicateCount },
            sourceDescription: previews.count == 1 ? previews[0].sourceDescription : "\(previews.count) export files",
            warnings: Array(Set(previews.flatMap(\.warnings))).sorted())
    }
}

struct BrowserImportReceipt: Equatable, Sendable {
    var bookmarksAdded = 0
    var historyAdded = 0
    var duplicatesSkipped = 0
    var invalidSkipped = 0
    var historyCapacitySkipped = 0
    var totalAdded: Int { bookmarksAdded + historyAdded }
}
struct BrowserImportPlan: Sendable {
    var bookmarks: [BrowserImportEntry]
    var history: [BrowserImportEntry]
    var receipt: BrowserImportReceipt
}

enum BrowserImportError: LocalizedError, Equatable {
    case fileTooLarge, tooManyEntries, malformedFile, unsupportedFormat, unsupportedHistory
    case sensitiveExport, archiveNeedsExpansion, fileAccess, canceled
    var errorDescription: String? {
        switch self {
        case .fileTooLarge: "Choose an export smaller than 32 MB. Your current library has not changed."
        case .tooManyEntries: "This export exceeds the 100,000-entry import limit. Export a smaller selection."
        case .malformedFile: "The export is incomplete or could not be read. Export it again and try another file."
        case .unsupportedFormat: "Choose a bookmarks HTML file, Safari history JSON, Chrome history JSON, or a supported history CSV."
        case .unsupportedHistory: "This history format is not supported. Use Safari History.json, Chrome's history JSON, or CSV with URL and an explicit visit timestamp."
        case .sensitiveExport: "This is a password or payment export. Choose only your bookmarks or history export."
        case .archiveNeedsExpansion: "Expand the Safari or Takeout ZIP in Finder, then choose only the bookmarks HTML or history JSON files."
        case .fileAccess: "The selected export could not be opened. Choose the file again."
        case .canceled: "Import canceled. Your library has not changed."
        }
    }
}

struct BrowserImportLimits: Sendable {
    var maximumBytes = 32 * 1_024 * 1_024
    var maximumEntries = 100_000
    var maximumURLBytes = 8_192
    var maximumTitleScalars = 4_096
    var maximumFieldBytes = 65_536
}

enum BrowserImportValidation {
    static func normalizedURL(_ raw: String, limit: Int = 8_192) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= limit,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        parts.scheme = scheme; parts.host = host.lowercased()
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        guard let url = parts.url, url.host != nil, url.absoluteString.utf8.count <= limit else { return nil }
        return url.absoluteString
    }
    static func title(_ raw: String?, url: String, limit: Int = 4_096) -> String? {
        let source = raw ?? ""
        guard source.unicodeScalars.count <= limit else { return nil }
        var cleaned = "", pendingSpace = false
        for scalar in source.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = !cleaned.isEmpty
                continue
            }
            guard !CharacterSet.controlCharacters.contains(scalar) else { continue }
            if pendingSpace { cleaned.append(" "); pendingSpace = false }
            cleaned.unicodeScalars.append(scalar)
        }
        return cleaned.isEmpty ? URL(string: url)?.host ?? url : cleaned
    }
    static func validDate(_ date: Date, now: Date) -> Bool {
        date.timeIntervalSince1970.isFinite && date.timeIntervalSince1970 >= 0 && date <= now.addingTimeInterval(86_400)
    }
    static func key(_ entry: BrowserImportEntry) -> String {
        let url = normalizedURL(entry.url) ?? entry.url
        let microseconds = (entry.date.timeIntervalSince1970 * 1_000_000).rounded()
        let stamp = microseconds.isFinite && microseconds >= Double(Int64.min) && microseconds < Double(Int64.max)
            ? String(Int64(microseconds)) : "invalid"
        return entry.kind.rawValue + "\u{0}" + url + (entry.kind == .history ? "\u{0}" + stamp : "")
    }
    static func unique(_ entries: [BrowserImportEntry]) -> (entries: [BrowserImportEntry], duplicates: Int) {
        var seen = Set<String>(), output: [BrowserImportEntry] = []
        for entry in entries where seen.insert(key(entry)).inserted { output.append(entry) }
        return (output, entries.count - output.count)
    }
}

/// Additive merge for the storage owner to commit through its encrypted writer.
/// Existing IDs/records survive. Imported history only fills remaining capacity.
/// Recompute against the current library immediately before committing.
enum BrowserImportMerge {
    static func plan(_ preview: BrowserImportPreview, kinds: Set<BrowserImportKind>,
                     existingBookmarks: [BrowserImportEntry], existingHistory: [BrowserImportEntry],
                     historyLimit: Int = 3_000, now: Date = Date()) -> BrowserImportPlan {
        var bookmarks = existingBookmarks, history = existingHistory
        var receipt = BrowserImportReceipt(duplicatesSkipped: preview.duplicateCount, invalidSkipped: preview.skippedCount)
        var seen = Set((existingBookmarks + existingHistory).map(BrowserImportValidation.key))
        var newHistory: [BrowserImportEntry] = []
        for var entry in preview.entries where kinds.contains(entry.kind) {
            guard let url = BrowserImportValidation.normalizedURL(entry.url),
                  let title = BrowserImportValidation.title(entry.title, url: url),
                  BrowserImportValidation.validDate(entry.date, now: now) else { receipt.invalidSkipped += 1; continue }
            entry.url = url; entry.title = title
            guard seen.insert(BrowserImportValidation.key(entry)).inserted else { receipt.duplicatesSkipped += 1; continue }
            if entry.kind == .bookmarks { bookmarks.append(entry); receipt.bookmarksAdded += 1 }
            else { newHistory.append(entry) }
        }
        newHistory.sort { $0.date > $1.date }
        let remaining = max(0, historyLimit - existingHistory.count)
        receipt.historyAdded = min(remaining, newHistory.count)
        receipt.historyCapacitySkipped = newHistory.count - receipt.historyAdded
        history.append(contentsOf: newHistory.prefix(remaining))
        if receipt.historyAdded > 0 { history.sort { $0.date > $1.date } }
        return BrowserImportPlan(bookmarks: bookmarks, history: history, receipt: receipt)
    }
}
