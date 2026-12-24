import Foundation
import CoreFoundation

/// Portable parsers for user-selected exports. Supported history schemas are
/// Apple's Safari history v1 and Google's documented Chrome history JSON.
enum BrowserImportParser {
    static func parse(_ data: Data, filename: String = "", now: Date = Date(), limits: BrowserImportLimits = .init()) throws -> BrowserImportPreview {
        guard data.count <= limits.maximumBytes else { throw BrowserImportError.fileTooLarge }
        if filename.lowercased().hasSuffix(".zip") || data.starts(with: [0x50, 0x4b, 0x03, 0x04]) { throw BrowserImportError.archiveNeedsExpansion }
        let text: String
        if data.starts(with: [0xff, 0xfe]), let decoded = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { text = decoded }
        else if data.starts(with: [0xfe, 0xff]), let decoded = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { text = decoded }
        else if let decoded = String(data: data, encoding: .utf8) { text = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")) }
        else { throw BrowserImportError.malformedFile }
        let first = text.first(where: { !$0.isWhitespace })
        if first == "<" { return try BookmarkHTMLParser.parse(text, now: now, limits: limits) }
        if first == "{" || first == "[" { return try parseJSON(text, now: now, limits: limits) }
        return try HistoryCSVParser.parse(text, now: now, limits: limits)
    }
    static func parseJSON(_ text: String, now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        var depth = 0, quoted = false, escaped = false
        for byte in text.utf8 {
            if quoted { if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { quoted = false }; continue }
            if byte == 34 { quoted = true }
            else if byte == 123 || byte == 91 { depth += 1; if depth > 64 { throw BrowserImportError.malformedFile } }
            else if byte == 125 || byte == 93 { depth -= 1 }
        }
        let value: Any
        do { value = try JSONSerialization.jsonObject(with: Data(text.utf8)) }
        catch { throw BrowserImportError.malformedFile }
        guard let object = value as? [String: Any] else { throw BrowserImportError.unsupportedHistory }
        let rows: [Any], source: String
        if let metadata = object["metadata"] as? [String: Any] {
            guard metadata["data_type"] as? String == "history" else { throw BrowserImportError.unsupportedFormat }
            guard integer(metadata["schema_version"]) == 1, let history = object["history"] as? [Any] else { throw BrowserImportError.unsupportedHistory }
            rows = history; source = "Safari history JSON"
        } else if let history = object["Browser History"] as? [Any] { rows = history; source = "Chrome history JSON" }
        else { throw BrowserImportError.unsupportedHistory }
        guard rows.count <= limits.maximumEntries else { throw BrowserImportError.tooManyEntries }
        var entries: [BrowserImportEntry] = [], skipped = 0
        for item in rows {
            guard let row = item as? [String: Any], let raw = row["url"] as? String,
                  let url = BrowserImportValidation.normalizedURL(raw, limit: limits.maximumURLBytes),
                  let stamp = integer(row["time_usec"]), let date = microsecondDate(stamp, now: now),
                  let title = BrowserImportValidation.title(row["title"] as? String, url: url, limit: limits.maximumTitleScalars) else { skipped += 1; continue }
            entries.append(BrowserImportEntry(kind: .history, url: url, title: title, date: date))
        }
        let unique = BrowserImportValidation.unique(entries)
        return BrowserImportPreview(entries: unique.entries, skippedCount: skipped, duplicateCount: unique.duplicates, sourceDescription: source)
    }
    static func integer(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return Int64(number.stringValue)
        }
        return (value as? String).flatMap(Int64.init)
    }
    static func microsecondDate(_ value: Int64, now: Date) -> Date? {
        let date = Date(timeIntervalSince1970: Double(value) / 1_000_000)
        return BrowserImportValidation.validDate(date, now: now) ? date : nil
    }
}
