import Foundation

struct MarkdownDocument: Equatable, Sendable {
    var blocks: [MarkdownBlock]
    init(_ source: String, trackTasks: Bool = false) {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        blocks = MarkdownParser.parse(lines, lineOffset: trackTasks ? 0 : nil)
    }
    var plainText: String { blocks.map(\.plainText).joined(separator: "\n\n") }
}

indirect enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String, isClosed: Bool)
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case quote([MarkdownBlock])
    case rule
    case table(MarkdownTable)

    var plainText: String {
        switch self {
        case .paragraph(let text), .heading(_, let text): return MarkdownInline.plainText(text)
        case .code(_, let text, _): return text
        case .list(let ordered, let start, let items):
            return items.enumerated().map { index, item in
                let marker = ordered ? "\(start + index)." : "•"
                let task = item.checked.map { $0 ? "[x] " : "[ ] " } ?? ""
                return marker + " " + task + item.blocks.map(\.plainText).joined(separator: "\n")
            }.joined(separator: "\n")
        case .quote(let blocks): return blocks.map(\.plainText).joined(separator: "\n\n")
        case .rule: return "—"
        case .table(let table):
            return ([table.headers] + table.rows).map { $0.map(MarkdownInline.plainText).joined(separator: "\t") }.joined(separator: "\n")
        }
    }
}

struct MarkdownListItem: Equatable, Sendable {
    var checked: Bool?
    var blocks: [MarkdownBlock]
    var task: MarkdownTaskLocation?
}

/// Assigned only when editing a notebook. Matching the parsed marker as
/// well as its line avoids changing duplicate labels or code examples.
struct MarkdownTaskLocation: Equatable, Sendable {
    let line: Int
    let markerAndText: String

    func toggle(in source: inout String) {
        let lines = source.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        guard lines.indices.contains(line),
              let range = lines[line].range(of: markerAndText, options: [.backwards, .literal]),
              lines[line][range.upperBound...].allSatisfy(\.isWhitespace),
              ["[ ]", "[x]", "[X]"].contains(String(markerAndText.prefix(3))) else { return }
        let next = markerAndText.hasPrefix("[ ]") ? "x" : " "
        let index = source.index(after: range.lowerBound)
        source.replaceSubrange(index...index, with: next)
    }
}

struct MarkdownTable: Equatable, Sendable {
    enum Alignment: Equatable, Sendable { case leading, center, trailing }
    var headers: [String]
    var alignments: [Alignment]
    var rows: [[String]]
}

enum MarkdownInline {
    private static let reference = try! NSRegularExpression(
        pattern: #"[\[【［]\s*[1-5](?:\s*[,，]\s*[1-5]){0,4}\s*[\]】］]"#)
    private static let sourceNumber = try! NSRegularExpression(pattern: "[1-5]")

    static func safeLink(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
    static func attributed(_ source: String, citations: [URL?] = []) -> AttributedString {
        var text = (try? AttributedString(markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
        // Text renders locally. Strip image attributes entirely so alt text is
        // the only representation, and remove every unsupported link scheme.
        let ranges = text.runs.map(\.range)
        for range in ranges {
            text[range].imageURL = nil
            if let link = text[range].link, safeLink(link) == nil || (!citations.isEmpty && !citations.contains(link)) {
                text[range].link = nil
            }
        }
        // Preserve the displayed numbers and the Markdown copied by the user.
        // A model-written destination cannot substitute for a provider result.
        guard !citations.isEmpty else { return text }
        let display = String(text.characters)
        for marker in reference.matches(in: display, range: NSRange(display.startIndex..., in: display)) {
            let numbers = sourceNumber.matches(in: display, range: marker.range)
            for number in numbers {
                guard let ordinal = Int((display as NSString).substring(with: number.range)) else { continue }
                let index = ordinal - 1
                let span = numbers.count == 1 ? marker.range : number.range
                guard citations.indices.contains(index), let link = citations[index], let safe = safeLink(link),
                      let match = Range<AttributedString.Index>(span, in: text),
                      text[match].inlinePresentationIntent?.contains(.code) != true else { continue }
                text[match].link = safe
            }
        }
        return text
    }
    static func plainText(_ source: String) -> String { String(attributed(source).characters) }
}

private enum MarkdownParser {
    private struct Fence { var marker: Character; var count: Int; var language: String? }
    private struct Marker { var indent: Int; var contentIndent: Int; var ordered: Bool; var number: Int; var content: String }
    private static let listExpression = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*]|[0-9]{1,9}[.)])([ \t]+)(.*)$"#)
    private static let headingExpression = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?:[ \t]+(.*)|$)"#)

    static func parse(_ lines: [String], depth: Int = 0, lineOffset: Int? = nil) -> [MarkdownBlock] {
        // Bound recursive quotes/lists while preserving excessive nesting as text.
        guard depth < 24 else { return [.paragraph(lines.joined(separator: "\n"))] }
        var blocks: [MarkdownBlock] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { index += 1; continue }
            if let fence = fence(line) {
                index += 1
                var code: [String] = []
                while index < lines.count && !closes(lines[index], fence: fence) { code.append(lines[index]); index += 1 }
                let closed = index < lines.count
                if closed { index += 1 }
                blocks.append(.code(language: fence.language, text: code.joined(separator: "\n"), isClosed: closed))
            } else if let heading = heading(line) {
                blocks.append(.heading(level: heading.0, text: heading.1)); index += 1
            } else if isRule(line) {
                blocks.append(.rule); index += 1
            } else if quoteContent(line) != nil {
                var quoted: [String] = []
                while index < lines.count, let content = quoteContent(lines[index]) { quoted.append(content); index += 1 }
                blocks.append(.quote(parse(quoted, depth: depth + 1, lineOffset: lineOffset.map { $0 + index - quoted.count })))
            } else if let marker = listMarker(line), marker.indent <= 3 {
                blocks.append(parseList(lines, index: &index, first: marker, depth: depth, lineOffset: lineOffset))
            } else if index + 1 < lines.count, let table = tableStart(line, separator: lines[index + 1]) {
                var table = table
                index += 2
                while index < lines.count, let cells = tableCells(lines[index]), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    table.rows.append(Array((cells + Array(repeating: "", count: table.headers.count)).prefix(table.headers.count)))
                    index += 1
                }
                blocks.append(.table(table))
            } else if index + 1 < lines.count, let level = setextLevel(lines[index + 1]) {
                blocks.append(.heading(level: level, text: line.trimmingCharacters(in: .whitespaces))); index += 2
            } else {
                var paragraph = [line]
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    if startsBlock(lines[index]) { break }
                    if index + 1 < lines.count && (tableStart(lines[index], separator: lines[index + 1]) != nil || setextLevel(lines[index + 1]) != nil) { break }
                    paragraph.append(lines[index]); index += 1
                }
                blocks.append(.paragraph(paragraphText(paragraph)))
            }
        }
        return blocks
    }

    private static func parseList(_ lines: [String], index: inout Int, first: Marker, depth: Int, lineOffset: Int?) -> MarkdownBlock {
        var items: [MarkdownListItem] = []
        while index < lines.count, let marker = listMarker(lines[index]), marker.indent == first.indent, marker.ordered == first.ordered {
            let line = lineOffset.map { $0 + index }
            var content = marker.content
            var checked: Bool?
            if content.count >= 3 {
                let prefix = String(content.prefix(3))
                let rest = content.dropFirst(3)
                if ["[ ]", "[x]", "[X]"].contains(prefix), rest.isEmpty || rest.first?.isWhitespace == true {
                    checked = prefix != "[ ]"; content = rest.trimmingCharacters(in: .whitespaces)
                }
            }
            var body = [content]
            index += 1
            var afterBlank = false
            while index < lines.count {
                let line = lines[index]
                if line.trimmingCharacters(in: .whitespaces).isEmpty { body.append(""); index += 1; afterBlank = true; continue }
                if let next = listMarker(line), next.indent <= first.indent { break }
                let indent = indentation(line)
                if indent > first.indent {
                    body.append(strippingIndent(line, columns: min(indent, marker.contentIndent)))
                    index += 1; afterBlank = false; continue
                }
                if afterBlank || startsBlock(line) { break }
                body.append(line); index += 1
            }
            let task = checked == nil ? nil : line.map { MarkdownTaskLocation(line: $0, markerAndText: marker.content) }
            items.append(MarkdownListItem(checked: checked, blocks: parse(body, depth: depth + 1, lineOffset: line), task: task))
        }
        return .list(ordered: first.ordered, start: first.number, items: items)
    }

    private static func paragraphText(_ lines: [String]) -> String {
        var result = ""
        for (index, line) in lines.enumerated() {
            let hardBreak = line.hasSuffix("  ") || (line.hasSuffix("\\") && !line.hasSuffix("\\\\"))
            var text = line.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix("\\") && !line.hasSuffix("\\\\") { text.removeLast() }
            result += text
            if index + 1 < lines.count { result += hardBreak ? "\n" : " " }
        }
        return result
    }
    private static func startsBlock(_ line: String) -> Bool {
        fence(line) != nil || heading(line) != nil || isRule(line) || quoteContent(line) != nil || listMarker(line).map { $0.indent <= 3 } == true
    }
    private static func shallow(_ line: String) -> Substring? {
        let count = line.prefix(while: { $0 == " " }).count
        return count <= 3 ? line.dropFirst(count) : nil
    }
    private static func fence(_ line: String) -> Fence? {
        guard let trimmed = shallow(line), let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == marker }).count
        guard count >= 3 else { return nil }
        let info = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard marker != "`" || !info.contains("`") else { return nil }
        return Fence(marker: marker, count: count, language: info.split(whereSeparator: \.isWhitespace).first.map { String($0.prefix(40)) })
    }
    private static func closes(_ line: String, fence: Fence) -> Bool {
        guard let trimmed = shallow(line) else { return false }
        let count = trimmed.prefix(while: { $0 == fence.marker }).count
        return count >= fence.count && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }
    private static func heading(_ line: String) -> (Int, String)? {
        guard let match = headingExpression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let marker = Range(match.range(at: 1), in: line) else { return nil }
        let content = Range(match.range(at: 2), in: line).map { String(line[$0]) } ?? ""
        return (line[marker].count, content.replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression))
    }
    private static func isRule(_ line: String) -> Bool {
        guard let trimmed = shallow(line) else { return false }
        let text = trimmed.filter { !$0.isWhitespace }
        return text.count >= 3 && text.first.map { ["-", "*", "_"].contains($0) && text.allSatisfy { $0 == text.first } } == true
    }
    private static func setextLevel(_ line: String) -> Int? {
        guard let trimmed = shallow(line) else { return nil }
        let text = trimmed.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty && text.allSatisfy({ $0 == "=" }) { return 1 }
        if !text.isEmpty && text.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }
    private static func quoteContent(_ line: String) -> String? {
        guard let trimmed = shallow(line), trimmed.first == ">" else { return nil }
        let content = trimmed.dropFirst()
        return String(content.first == " " ? content.dropFirst() : content)
    }
    private static func indentation(_ line: String) -> Int {
        var column = 0
        for character in line { if character == " " { column += 1 } else if character == "\t" { column += 4 - column % 4 } else { break } }
        return column
    }
    private static func strippingIndent(_ line: String, columns: Int) -> String {
        var end = line.startIndex
        var column = 0
        while end < line.endIndex && column < columns {
            if line[end] == " " { column += 1 } else if line[end] == "\t" { column += 4 - column % 4 } else { break }
            end = line.index(after: end)
        }
        return String(line[end...])
    }
    private static func listMarker(_ line: String) -> Marker? {
        guard let match = listExpression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        let pieces = (1...4).map { Range(match.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
        let ordered = pieces[1].count > 1
        return Marker(indent: indentation(pieces[0]), contentIndent: indentation(pieces[0] + String(repeating: " ", count: pieces[1].count) + pieces[2]), ordered: ordered, number: ordered ? Int(pieces[1].dropLast()) ?? 1 : 1, content: pieces[3])
    }
    private static func tableStart(_ header: String, separator: String) -> MarkdownTable? {
        guard let headers = tableCells(header), let cells = tableCells(separator), headers.count == cells.count else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in cells {
            guard cell.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil else { return nil }
            alignments.append(cell.hasPrefix(":") && cell.hasSuffix(":") ? .center : cell.hasSuffix(":") ? .trailing : .leading)
        }
        return MarkdownTable(headers: headers, alignments: alignments, rows: [])
    }
    private static func tableCells(_ line: String) -> [String]? {
        let text = line.trimmingCharacters(in: .whitespaces)
        let chars = Array(text)
        var cells = [""]
        var codeTicks = 0
        var separator = false
        var index = 0
        while index < chars.count {
            let character = chars[index]
            if character == "\\" && index + 1 < chars.count {
                cells[cells.count - 1].append(character); cells[cells.count - 1].append(chars[index + 1]); index += 2; continue
            }
            if character == "`" {
                var count = 1
                while index + count < chars.count && chars[index + count] == "`" { count += 1 }
                if codeTicks == 0 { codeTicks = count } else if codeTicks == count { codeTicks = 0 }
                cells[cells.count - 1] += String(repeating: "`", count: count); index += count; continue
            }
            if character == "|" && codeTicks == 0 { cells.append(""); separator = true }
            else { cells[cells.count - 1].append(character) }
            index += 1
        }
        guard separator else { return nil }
        if text.first == "|" && cells.first == "" { cells.removeFirst() }
        if text.last == "|" && cells.last == "" { cells.removeLast() }
        return cells.isEmpty ? nil : cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
