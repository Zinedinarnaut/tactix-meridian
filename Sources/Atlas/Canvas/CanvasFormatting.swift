import Foundation

/// Formatting always edits Markdown, never an independent attributed-text copy.
/// Offsets match TextKit (UTF-16), including before and after a replacement.
enum CanvasFormat: String, CaseIterable {
    case body = "Paragraph", title = "Heading 1", heading = "Heading 2", subheading = "Heading 3"
    case bold = "Bold", italic = "Italic", strike = "Strikethrough", code = "Inline code", link = "Link"
    case list = "Bullet list", numbered = "Numbered list", task = "Checklist", quote = "Block quote"
    case indent = "Indent", outdent = "Outdent", comment = "Toggle comment"

    var icon: String {
        switch self {
        case .body: "text.alignleft"
        case .title: "1.square"
        case .heading: "2.square"
        case .subheading: "3.square"
        case .bold: "bold"
        case .italic: "italic"
        case .strike: "strikethrough"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .list: "list.bullet"
        case .numbered: "list.number"
        case .task: "checklist"
        case .quote: "text.quote"
        case .indent: "increase.indent"
        case .outdent: "decrease.indent"
        case .comment: "text.bubble"
        }
    }

    var shortcut: String? {
        switch self {
        case .bold: "⌘B"
        case .italic: "⌘I"
        case .strike: "⇧⌘X"
        case .link: "⌘K"
        case .code: "⇧⌘C"
        case .body: "⌥⌘0"
        case .title: "⌥⌘1"
        case .heading: "⌥⌘2"
        case .subheading: "⌥⌘3"
        case .numbered: "⇧⌘7"
        case .list: "⇧⌘8"
        case .quote: "⇧⌘9"
        case .indent: "⌘]"
        case .outdent: "⌘["
        case .comment: "⌘/"
        case .task: nil
        }
    }

    var help: String { shortcut.map { rawValue + "   " + $0 } ?? rawValue }

    /// Foundation may construct a Range starting in the second UTF-16 unit
    /// of a surrogate pair. Require full character boundaries before editing.
    static func valid(_ selection: NSRange, in text: String) -> Bool {
        guard selection.location >= 0, selection.length >= 0,
              selection.location <= text.utf16.count,
              selection.length <= text.utf16.count - selection.location,
              let range = Range(selection, in: text) else { return false }
        return range.lowerBound.samePosition(in: text) != nil && range.upperBound.samePosition(in: text) != nil
    }

    static func commentPrefix(_ language: String?) -> String? {
        switch language?.lowercased() {
        case "py","python","ruby","rb","bash","shell","sh","zsh","yaml","yml","r","toml","powershell": "# "
        case "sql","lua","haskell": "-- "
        case "json","html","css","xml",nil: nil
        default: "// "
        }
    }

    struct Span: Equatable {
        let style: CanvasFormat
        let range: NSRange
        let content: NSRange

        func covers(_ selection: NSRange) -> Bool {
            range == selection || (selection.location >= content.location && NSMaxRange(selection) <= NSMaxRange(content))
        }
    }

    // Parse only within the requested lines. Code spans take precedence over
    // markup that happens to occur inside literal source.
    private static let patterns: [(CanvasFormat, NSRegularExpression)] = [
        (.code, try! NSRegularExpression(pattern: #"(?<!`)(`{1,8})(.+?)\1(?!`)"#)),
        (.link, try! NSRegularExpression(pattern: #"(?<!!)\[([^\[\]\n\r]*)\]\([^()\n\r]+\)"#)),
        (.bold, try! NSRegularExpression(pattern: #"(\*\*|__)(.+?)\1"#)),
        (.strike, try! NSRegularExpression(pattern: #"(~~)(.+?)\1"#)),
        (.italic, try! NSRegularExpression(pattern: #"(?<![\w_])(_)(?=[^\s_])(.+?)(?<!\s)\1(?![\w_])"#)),
        (.italic, try! NSRegularExpression(pattern: #"(?<!\*)(\*)(?=[^\s*])(.+?)(?<!\s)\1(?!\*)"#))
    ]
    static func inline(_ text: String, in region: NSRange) -> [Span] {
        var spans: [Span] = []
        var literals: [NSRange] = []
        for (style, expression) in patterns {
            var literal = 0
            expression.enumerateMatches(in: text, range: region) { match, _, stop in
                guard let match else { return }
                while literal < literals.count, NSMaxRange(literals[literal]) <= match.range.location { literal += 1 }
                if literal < literals.count, NSLocationInRange(match.range.location, literals[literal]) { return }
                let content = match.range(at: style == .link ? 1 : 2)
                spans.append(Span(style: style, range: match.range, content: content))
                if style == .code { literals.append(match.range) }
                if spans.count >= 3_000 { stop.pointee = true }
            }
        }
        return spans
    }

    struct Line {
        let range: NSRange
        let indentation: String
        let prefix: String
        let style: CanvasFormat
        var marker: NSRange { NSRange(location: range.location + indentation.utf16.count, length: prefix.utf16.count) }
        var content: NSRange { NSRange(location: NSMaxRange(marker), length: NSMaxRange(range) - NSMaxRange(marker)) }
    }

    private static let linePrefix = try! NSRegularExpression(pattern: #"^([ \t]*)(#{1,6}[ \t]+|>[ \t]+|[-+*][ \t]+\[[xX ]\][ \t]+|[-+*][ \t]+|[0-9]{1,9}[.)][ \t]+)?"#)
    static func lines(_ text: String, in selection: NSRange) -> [Line] {
        let source = text as NSString
        let region = source.lineRange(for: selection)
        var location = region.location
        var lines: [Line] = []
        repeat {
            var end = 0, contents = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contents - location)
            let match = linePrefix.firstMatch(in: text, range: range)
            let indent = match.map { source.substring(with: $0.range(at: 1)) } ?? ""
            let prefix = match.flatMap { $0.range(at: 2).location == NSNotFound ? nil : source.substring(with: $0.range(at: 2)) } ?? ""
            let style: CanvasFormat
            switch prefix.first {
            case "#": style = prefix.hasPrefix("###") ? .subheading : prefix.hasPrefix("##") ? .heading : .title
            case ">": style = .quote
            case "-", "*", "+": style = prefix.contains("[") ? .task : .list
            case nil: style = .body
            default: style = .numbered
            }
            lines.append(.init(range: range, indentation: indent, prefix: prefix, style: style))
            location = end
        } while location < NSMaxRange(region)
        return lines
    }

    static func active(_ text: String, selection: NSRange) -> Set<CanvasFormat> {
        guard valid(selection, in: text) else { return [] }
        let first = NSRange(location: selection.location, length: 0)
        let line = (text as NSString).lineRange(for: first)
        guard line.length < 32_768 else { return [] }
        var result = Set(inline(text, in: line).filter { $0.covers(selection) }.map(\.style))
        result.insert(lines(text, in: first).first?.style ?? .body)
        return result
    }

    private var marker: String? {
        switch self {
        case .bold: "**"
        case .italic: "_"
        case .strike: "~~"
        case .code: "`"
        default: nil
        }
    }

    func apply(to document: inout CanvasDocument, selection: NSRange, spaces: Int = 4) throws -> NSRange {
        let text = document.text
        guard Self.valid(selection, in: text) else { throw CanvasEditError.stale }
        var changes: [(NSRange, String)] = []
        if let marker {
            let source = text as NSString
            let regions = Self.lines(text, in: selection)
            for line in regions {
                let hit = selection.length == 0 ? selection : NSIntersectionRange(line.range, selection)
                guard selection.length == 0 || hit.length > 0 else { continue }
                if let span = Self.inline(text, in: line.range).first(where: { $0.style == self && $0.covers(hit) }) {
                    changes += [(.init(location: span.range.location, length: span.content.location - span.range.location), ""),
                                (.init(location: NSMaxRange(span.content), length: NSMaxRange(span.range) - NSMaxRange(span.content)), "")]
                } else if hit.length == 0 {
                    let count = marker.utf16.count
                    if hit.location >= count, NSMaxRange(hit) + count <= source.length,
                       source.substring(with: NSRange(location: hit.location - count, length: count * 2)) == marker + marker {
                        changes.append((.init(location: hit.location - count, length: count * 2), ""))
                    } else {
                        let value = source.replacingCharacters(in: hit, with: marker + marker)
                        document.record(value, label: rawValue, language: document.language)
                        return NSRange(location: hit.location + count, length: 0)
                    }
                } else {
                    let passage = source.substring(with: hit)
                    let trimmed = passage.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let start = hit.location + (passage as NSString).range(of: trimmed).location
                    let delimiter = self == .code && trimmed.contains("`") ? "``" : marker
                    changes += [(.init(location: start, length: 0), delimiter),
                                (.init(location: start + trimmed.utf16.count, length: 0), delimiter)]
                }
            }
        } else if self != .link {
            let source = text as NSString
            let lines = Self.lines(text, in: selection)
            let nonempty = lines.filter { $0.range.length > 0 || lines.count == 1 }
            let comment = Self.commentPrefix(document.language)
            let remove = nonempty.allSatisfy { line in
                if self == .comment, let comment { return source.substring(with: line.range).dropFirst(line.indentation.count).hasPrefix(comment) }
                return line.style == self
            }
            let tab = String(repeating: " ", count: min(8, max(1, spaces)))
            for (n, line) in nonempty.enumerated() {
                let insertion = NSRange(location: line.range.location, length: 0)
                switch self {
                case .indent:
                    changes.append((insertion, tab))
                case .outdent:
                    let length = line.indentation.hasPrefix("\t") ? 1 : line.indentation.prefix(tab.count).prefix(while: { $0 == " " }).count
                    if length > 0 { changes.append((.init(location: insertion.location, length: length), "")) }
                case .comment:
                    guard let comment else { continue }
                    changes.append((.init(location: line.marker.location, length: remove ? comment.utf16.count : 0), remove ? "" : comment))
                default:
                    let prefix: String = switch self {
                    case .title: "# "
                    case .heading: "## "
                    case .subheading: "### "
                    case .list: "- "
                    case .numbered: "\(n + 1). "
                    case .task: "- [ ] "
                    case .quote: "> "
                    default: ""
                    }
                    changes.append((line.marker, remove ? "" : prefix))
                }
            }
        }
        return try Self.commit(changes, label: rawValue, selection: selection, document: &document)
    }

    private static func commit(_ changes: [(NSRange, String)], label: String,
                               selection: NSRange, document: inout CanvasDocument) throws -> NSRange {
        var start = selection.location, end = NSMaxRange(selection)
        let source = NSMutableString(string: document.text)
        for (old, replacement) in changes.reversed() {
            let delta = replacement.utf16.count - old.length
            if old.location <= start { start = max(old.location + replacement.utf16.count, start + delta) }
            if old.location < end { end = max(old.location + replacement.utf16.count, end + delta) }
            source.replaceCharacters(in: old, with: replacement)
        }
        let range = NSRange(location: start, length: max(0, end - start))
        guard Self.valid(range, in: source as String) else { throw CanvasEditError.stale }
        document.record(source as String, label: label, language: document.language)
        return range
    }
}

struct CanvasLink: Identifiable {
    let id = UUID()
    let revision: UUID
    let range: NSRange
    let existing: Bool
    var title: String
    var url: String

    init(document: CanvasDocument, selection: NSRange) throws {
        let text = document.text as NSString
        guard CanvasFormat.valid(selection, in: document.text), !text.substring(with: selection).contains(where: \.isNewline) else {
            throw CanvasEditError.stale
        }
        let span = CanvasFormat.inline(document.text, in: text.lineRange(for: selection)).first { $0.style == .link && $0.covers(selection) }
        self.revision = document.current.id
        range = span?.range ?? selection
        existing = span != nil
        title = text.substring(with: span?.content ?? selection)
        if let span {
            let start = NSMaxRange(span.content) + 2
            url = text.substring(with: NSRange(location: start, length: NSMaxRange(span.range) - start - 1))
        } else { url = "" }
    }

    var destination: String? {
        guard let value = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(value.scheme?.lowercased() ?? ""), value.host?.isEmpty == false,
              value.user == nil, value.password == nil else { return nil }
        return value.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    var valid: Bool {
        destination != nil && !title.contains(where: { $0 == "[" || $0 == "]" || $0.isNewline })
    }

    func apply(to document: inout CanvasDocument, removing: Bool = false) throws -> NSRange {
        guard revision == document.current.id, (removing && existing) || valid else { throw CanvasEditError.stale }
        let label = title.isEmpty ? url : title
        let text = removing ? label : "[\(label)](\(destination ?? ""))"
        let updated = (document.text as NSString).replacingCharacters(in: range, with: text)
        document.record(updated, label: removing ? "Remove link" : "Link", language: document.language)
        return NSRange(location: range.location + (removing ? 0 : 1), length: label.utf16.count)
    }
}
