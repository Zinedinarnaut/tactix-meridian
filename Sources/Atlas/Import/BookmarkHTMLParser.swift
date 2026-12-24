import Foundation

/// Bounded tokenizer for Netscape bookmark exports. It never instantiates a web
/// view, fetches favicons, executes markup or treats script text as bookmarks.
enum BookmarkHTMLParser {
    static func parse(_ text: String, now: Date, limits: BrowserImportLimits) throws -> BrowserImportPreview {
        let bytes = Array(text.utf8)
        var index = 0, entries: [BrowserImportEntry] = [], skipped = 0, attempts = 0, folders = 0
        var current: (href: String?, date: String?, title: [UInt8], invalid: Bool)?
        var inferredDates = false
        func finish() {
            guard let anchor = current else { return }
            current = nil
            guard !anchor.invalid, let raw = anchor.href,
                  let url = BrowserImportValidation.normalizedURL(decodeEntities(raw), limit: limits.maximumURLBytes),
                  let title = BrowserImportValidation.title(decodeEntities(String(decoding: anchor.title, as: UTF8.self)), url: url, limit: limits.maximumTitleScalars) else { skipped += 1; return }
            var date = now
            if let stamp = anchor.date.flatMap(Double.init), stamp.isFinite,
               BrowserImportValidation.validDate(Date(timeIntervalSince1970: stamp), now: now) { date = Date(timeIntervalSince1970: stamp) }
            else { inferredDates = true }
            entries.append(BrowserImportEntry(kind: .bookmarks, url: url, title: title, date: date))
        }
        while index < bytes.count {
            if bytes[index] != 60 {
                let start = index
                while index < bytes.count && bytes[index] != 60 { index += 1 }
                if var anchor = current, !anchor.invalid {
                    if anchor.title.count + index - start > limits.maximumTitleScalars * 4 { anchor.invalid = true; anchor.title = [] }
                    else { anchor.title.append(contentsOf: bytes[start..<index]) }
                    current = anchor
                }
                continue
            }
            if matches(bytes, at: index, ascii: "<!--") {
                var end = index + 4
                while end < bytes.count && !matches(bytes, at: end, ascii: "-->") { end += 1 }
                guard end < bytes.count else { throw BrowserImportError.malformedFile }
                index = end + 3; continue
            }
            let start = index + 1
            var end = start, quote: UInt8 = 0
            while end < bytes.count {
                let byte = bytes[end]
                if quote != 0 { if byte == quote { quote = 0 } }
                else if byte == 34 || byte == 39 { quote = byte }
                else if byte == 62 { break }
                end += 1
                guard end - start <= 1_048_576 else { throw BrowserImportError.malformedFile }
            }
            guard end < bytes.count, quote == 0 else { throw BrowserImportError.malformedFile }
            let tag = parseTag(Array(bytes[start..<end]))
            index = end + 1
            if !tag.closing && ["script", "style"].contains(tag.name) {
                let closing = "</" + tag.name
                while index < bytes.count {
                    if matches(bytes, at: index, ascii: closing) {
                        let next = index + closing.utf8.count
                        if next == bytes.count || [9, 10, 12, 13, 32, 47, 62].contains(bytes[next]) { break }
                    }
                    index += 1
                }
                guard index < bytes.count else { throw BrowserImportError.malformedFile }
                continue
            }
            if tag.name == "h3" && !tag.closing { folders += 1 }
            guard tag.name == "a" else { continue }
            if tag.closing { finish(); continue }
            finish()
            attempts += 1
            guard attempts <= limits.maximumEntries else { throw BrowserImportError.tooManyEntries }
            current = (tag.attributes["href"], tag.attributes["add_date"], [], tag.duplicateHref)
        }
        guard current == nil else { throw BrowserImportError.malformedFile }
        if attempts == 0 && !text.localizedCaseInsensitiveContains("NETSCAPE-Bookmark-file") { throw BrowserImportError.unsupportedFormat }
        let unique = BrowserImportValidation.unique(entries)
        var warnings: [String] = []
        if folders > 0 { warnings.append("Bookmark folders will be flattened into your saved sites.") }
        if inferredDates { warnings.append("Bookmarks without a saved date use the import date.") }
        return BrowserImportPreview(entries: unique.entries, skippedCount: skipped, duplicateCount: unique.duplicates,
            sourceDescription: "Bookmarks HTML", warnings: warnings)
    }
    private static func matches(_ bytes: [UInt8], at start: Int, ascii: String) -> Bool {
        let expected = Array(ascii.utf8)
        guard start + expected.count <= bytes.count else { return false }
        return expected.enumerated().allSatisfy { offset, byte in
            let value = bytes[start + offset]
            return (65...90).contains(value) ? value + 32 == byte : value == byte
        }
    }
    private struct Tag { var name: String; var closing: Bool; var attributes: [String: String]; var duplicateHref: Bool }
    private static func parseTag(_ bytes: [UInt8]) -> Tag {
        var i = 0
        func whitespace(_ byte: UInt8) -> Bool { [9, 10, 12, 13, 32].contains(byte) }
        while i < bytes.count && whitespace(bytes[i]) { i += 1 }
        let closing = i < bytes.count && bytes[i] == 47
        if closing { i += 1 }
        let nameStart = i
        while i < bytes.count && !whitespace(bytes[i]) && bytes[i] != 47 { i += 1 }
        let name = String(decoding: bytes[nameStart..<i], as: UTF8.self).lowercased()
        var attributes: [String: String] = [:], duplicate = false
        while i < bytes.count {
            while i < bytes.count && (whitespace(bytes[i]) || bytes[i] == 47) { i += 1 }
            let keyStart = i
            while i < bytes.count && !whitespace(bytes[i]) && bytes[i] != 61 && bytes[i] != 47 { i += 1 }
            guard i > keyStart else { if i < bytes.count { i += 1 }; continue }
            let key = String(decoding: bytes[keyStart..<i], as: UTF8.self).lowercased()
            while i < bytes.count && whitespace(bytes[i]) { i += 1 }
            guard i < bytes.count && bytes[i] == 61 else { continue }
            i += 1
            while i < bytes.count && whitespace(bytes[i]) { i += 1 }
            var quote: UInt8 = 0
            if i < bytes.count && [34, 39].contains(bytes[i]) { quote = bytes[i]; i += 1 }
            let valueStart = i
            if quote != 0 { while i < bytes.count && bytes[i] != quote { i += 1 } }
            else { while i < bytes.count && !whitespace(bytes[i]) { i += 1 } }
            if key == "href" || key == "add_date" {
                if key == "href" && attributes[key] != nil { duplicate = true }
                attributes[key] = String(decoding: bytes[valueStart..<i], as: UTF8.self)
            }
            if quote != 0 && i < bytes.count { i += 1 }
        }
        return Tag(name: name, closing: closing, attributes: attributes, duplicateHref: duplicate)
    }
    static func decodeEntities(_ text: String) -> String {
        let expression = try! NSRegularExpression(pattern: #"&(?:amp|quot|apos|lt|gt|nbsp|#[0-9]{1,10}|#x[0-9a-f]{1,8});"#, options: .caseInsensitive)
        let original = text as NSString, result = NSMutableString(string: text)
        let named = ["&amp;": "&", "&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for match in expression.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            let entity = original.substring(with: match.range).lowercased()
            var replacement = named[entity]
            if replacement == nil {
                let hex = entity.hasPrefix("&#x")
                if let code = UInt32(entity.dropFirst(hex ? 3 : 2).dropLast(), radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) { replacement = String(scalar) }
            }
            if let replacement { result.replaceCharacters(in: match.range, with: replacement) }
        }
        return result as String
    }
}
