import Foundation

enum HistoryCSVParser {
    static let sensitiveHeaders: Set<String> = ["password", "passwords", "passcode", "otpauth", "cardnumber", "creditcardnumber", "cvv", "cvc"]
    static func headerKey(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    static func parse(_ text: String, now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        let rows = try split(text, limits: limits)
        guard let header = rows.first, !header.isEmpty else { throw BrowserImportError.unsupportedFormat }
        let keys = header.map(headerKey)
        guard !keys.contains(where: sensitiveHeaders.contains) else { throw BrowserImportError.sensitiveExport }
        guard Set(keys).count == keys.count, let urlIndex = keys.firstIndex(where: { ["url", "uri", "address"].contains($0) }) else { throw BrowserImportError.unsupportedHistory }
        let dateNames: Set<String> = ["visitedat", "lastvisited", "date", "datetime", "timestamp", "lastvisittime", "timeusec", "timestampusec", "visitdate", "unixmicroseconds", "timestampms", "unixseconds"]
        guard let dateIndex = keys.firstIndex(where: dateNames.contains) else { throw BrowserImportError.unsupportedHistory }
        let titleIndex = keys.firstIndex(where: { ["title", "pagetitle", "name"].contains($0) })
        var entries: [BrowserImportEntry] = [], skipped = 0
        for row in rows.dropFirst() {
            if row.allSatisfy({ $0.isEmpty }) { continue }
            guard row.count == header.count,
                  let url = BrowserImportValidation.normalizedURL(row[urlIndex], limit: limits.maximumURLBytes),
                  let date = date(row[dateIndex], column: header[dateIndex], now: now),
                  let title = BrowserImportValidation.title(titleIndex.map { row[$0] }, url: url, limit: limits.maximumTitleScalars) else { skipped += 1; continue }
            entries.append(BrowserImportEntry(kind: .history, url: url, title: title, date: date))
        }
        let unique = BrowserImportValidation.unique(entries)
        return BrowserImportPreview(entries: unique.entries, skippedCount: skipped, duplicateCount: unique.duplicates, sourceDescription: "History CSV")
    }
    private static func date(_ text: String, column: String, now: Date) -> Date? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines), key = headerKey(column)
        var date: Date?
        if ["timeusec", "timestampusec", "visitdate", "unixmicroseconds"].contains(key), let number = Int64(value) { date = BrowserImportParser.microsecondDate(number, now: now) }
        else if column.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "last_visit_time", let number = Int64(value) {
            let offset: Int64 = 11_644_473_600_000_000
            if number >= offset { date = BrowserImportParser.microsecondDate(number - offset, now: now) }
        } else if key == "timestampms", let number = Double(value), number.isFinite { date = Date(timeIntervalSince1970: number / 1_000) }
        else if key == "unixseconds", let number = Double(value), number.isFinite { date = Date(timeIntervalSince1970: number) }
        else {
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = formatter.date(from: value)
            if date == nil { formatter.formatOptions = [.withInternetDateTime]; date = formatter.date(from: value) }
        }
        guard let date, BrowserImportValidation.validDate(date, now: now) else { return nil }
        return date
    }
    /// RFC 4180 fields, escaped quotes and quoted line breaks. Bounds apply
    /// before field allocation can grow beyond the configured limits.
    static func split(_ text: String, limits: BrowserImportLimits) throws -> [[String]] {
        let bytes = Array(text.utf8)
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = []
        var i = 0, quoted = false, afterQuote = false
        func appendField() throws {
            guard row.count < 128, let value = String(bytes: field, encoding: .utf8) else { throw BrowserImportError.malformedFile }
            row.append(value); field.removeAll(keepingCapacity: true); afterQuote = false
        }
        func appendRow() throws {
            try appendField(); rows.append(row); row.removeAll(keepingCapacity: true)
            guard rows.count <= limits.maximumEntries + 1 else { throw BrowserImportError.tooManyEntries }
        }
        while i < bytes.count {
            let byte = bytes[i]
            if quoted {
                if byte == 34 {
                    if i + 1 < bytes.count && bytes[i + 1] == 34 { field.append(34); i += 1 }
                    else { quoted = false; afterQuote = true }
                } else { field.append(byte) }
            } else if byte == 44 { try appendField() }
            else if byte == 10 || byte == 13 {
                try appendRow()
                if byte == 13 && i + 1 < bytes.count && bytes[i + 1] == 10 { i += 1 }
            } else if afterQuote {
                guard byte == 32 || byte == 9 else { throw BrowserImportError.malformedFile }
            } else if byte == 34 {
                guard field.isEmpty else { throw BrowserImportError.malformedFile }
                quoted = true
            } else { field.append(byte) }
            guard field.count <= limits.maximumFieldBytes else { throw BrowserImportError.malformedFile }
            i += 1
        }
        guard !quoted else { throw BrowserImportError.malformedFile }
        if !field.isEmpty || !row.isEmpty || afterQuote { try appendRow() }
        return rows
    }
}
