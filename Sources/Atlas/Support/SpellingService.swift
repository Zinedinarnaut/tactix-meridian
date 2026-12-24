import AppKit
import Foundation
import NaturalLanguage

struct SpellingCandidate: Sendable {
    let range: NSRange
    let alternatives: [String]
}

struct SpellingEdit: Equatable, Sendable {
    let range: NSRange
    let original: String
    let replacement: String
}

struct SpellingCorrectionResult: Sendable {
    let text: String
    let edits: [SpellingEdit]
    var changeCount: Int { edits.count }
    func mappingSelection(_ selection: NSRange) -> NSRange {
        SpellingSelection.map(selection, through: edits)
    }
}

@MainActor
protocol SpellingProviding {
    var preferredLanguage: String { get }
    func canCheck(_ text: String, language: String) -> Bool
    func candidates(in text: String, language: String) async -> [SpellingCandidate]
}

@MainActor
struct NativeSpellingProvider: SpellingProviding {
    var preferredLanguage: String {
        let checker = NSSpellChecker.shared
        let current = checker.language()
        return current.lowercased() == "multilingual"
            ? checker.userPreferredLanguages.first ?? Locale.preferredLanguages.first ?? Locale.current.identifier
            : current
    }

    func canCheck(_ text: String, language: String) -> Bool {
        let language = language.replacingOccurrences(of: "-", with: "_").split(separator: "_").first.map(String.init) ?? language
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        let expected = hypotheses[NLLanguage(rawValue: language)] ?? 0
        let strongest = hypotheses.values.max() ?? 0
        if strongest >= 0.8, expected < 0.2 { return false }
        let words = text.split(whereSeparator: \.isWhitespace).count
        return words < 4 ? expected >= 0.25 || strongest < 0.6 : expected >= 0.7
    }

    func candidates(in text: String, language: String) async -> [SpellingCandidate] {
        let checker = NSSpellChecker.shared
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }
        let length = (text as NSString).length
        var start = 0
        var result: [SpellingCandidate] = []
        while start < length, result.count < 128, !Task.isCancelled {
            let range = checker.checkSpelling(of: text, startingAt: start, language: language, wrap: false,
                                              inSpellDocumentWithTag: tag, wordCount: nil)
            guard SpellingProtection.valid(range, length: length), range.length > 0, range.location >= start else { break }
            let alternatives: [String]
            if let preferred = checker.correction(forWordRange: range, in: text, language: language, inSpellDocumentWithTag: tag) {
                alternatives = [preferred]
            } else {
                alternatives = checker.guesses(forWordRange: range, in: text, language: language, inSpellDocumentWithTag: tag) ?? []
            }
            result.append(SpellingCandidate(range: range, alternatives: alternatives))
            start = NSMaxRange(range)
            if result.count.isMultiple(of: 16) { await Task.yield() }
        }
        return result
    }
}

@MainActor
struct SpellingService {
    private let provider: any SpellingProviding
    init(provider: (any SpellingProviding)? = nil) { self.provider = provider ?? NativeSpellingProvider() }

    func correct(_ text: String, language: String? = nil) async -> SpellingCorrectionResult {
        let original = SpellingCorrectionResult(text: text, edits: [])
        guard !text.isEmpty, text.utf16.count <= 32_768, !Task.isCancelled else { return original }
        let language = language ?? provider.preferredLanguage
        let protected = SpellingProtection.ranges(in: text)
        let prose = SpellingProtection.prose(in: text, excluding: protected)
        guard provider.canCheck(prose, language: language) else { return original }
        let candidates = await provider.candidates(in: text, language: language)
        guard !Task.isCancelled else { return original }
        let string = text as NSString
        var grouped: [NSRange: [String]] = [:]
        for candidate in candidates.prefix(256) {
            guard SpellingProtection.eligible(candidate.range, in: text, protected: protected) else { continue }
            grouped[candidate.range, default: []] += candidate.alternatives
        }
        var edits: [SpellingEdit] = []
        var previousEnd = 0
        for range in grouped.keys.sorted(by: { $0.location < $1.location }) {
            guard range.location >= previousEnd else { continue }
            let word = string.substring(with: range)
            let alternatives = Set((grouped[range] ?? []).filter { SpellingProtection.plainLowercaseWord($0) && $0 != word })
            guard alternatives.count == 1, let replacement = alternatives.first,
                  SpellingProtection.similar(word, replacement) else { continue }
            edits.append(SpellingEdit(range: range, original: word, replacement: replacement))
            previousEnd = NSMaxRange(range)
        }
        let corrected = NSMutableString(string: text)
        for edit in edits.reversed() { corrected.replaceCharacters(in: edit.range, with: edit.replacement) }
        return SpellingCorrectionResult(text: corrected as String, edits: edits)
    }
}

enum SpellingProtection {
    private static let knownNames: Set<String> = ["ctos", "swiftui", "appkit", "chromium", "webkit", "postgres", "postgresql", "redis", "roblox", "mm2", "rbos"]
    static func valid(_ range: NSRange, length: Int) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.length >= 0
            && range.location <= length && range.length <= length - range.location
    }
    static func plainLowercaseWord(_ word: String) -> Bool {
        (2...32).contains(word.utf8.count) && word.utf8.allSatisfy { (97...122).contains($0) }
    }
    static func eligible(_ range: NSRange, in text: String, protected: [NSRange]? = nil) -> Bool {
        let string = text as NSString
        guard valid(range, length: string.length), range.length > 0 else { return false }
        let word = string.substring(with: range)
        guard plainLowercaseWord(word), !knownNames.contains(word),
              !(protected ?? ranges(in: text)).contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return false }
        func letterOrNumber(_ value: unichar) -> Bool { (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value) || value == 95 }
        if range.location > 0, letterOrNumber(string.character(at: range.location - 1)) { return false }
        if NSMaxRange(range) < string.length, letterOrNumber(string.character(at: NSMaxRange(range))) { return false }
        return true
    }
    static func similar(_ original: String, _ replacement: String) -> Bool {
        // Limit this operation to spelling-sized edits, not word rewrites.
        let a = Array(original.utf8), b = Array(replacement.utf8)
        guard abs(a.count - b.count) <= 2 else { return false }
        var previous = Array(0...b.count)
        for i in a.indices {
            var next = [i + 1] + Array(repeating: 0, count: b.count)
            for j in b.indices { next[j + 1] = min(next[j] + 1, previous[j + 1] + 1, previous[j] + (a[i] == b[j] ? 0 : 1)) }
            previous = next
        }
        return previous[b.count] <= 2
    }
    static func ranges(in text: String) -> [NSRange] {
        let string = text as NSString
        let full = NSRange(location: 0, length: string.length)
        var result: [NSRange] = []
        func matches(_ pattern: String, options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
            (try? NSRegularExpression(pattern: pattern, options: options))?.matches(in: text, range: full) ?? []
        }
        var fence: (character: Character, count: Int, start: Int)?
        for match in matches(#"(?m)^[ \t]{0,3}(`{3,}|~{3,})([^\r\n]*)"#) {
            let delimiter = string.substring(with: match.range(at: 1))
            let tail = string.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            if let current = fence {
                if delimiter.first == current.character, delimiter.count >= current.count, tail.isEmpty {
                    let end = NSMaxRange(string.lineRange(for: match.range))
                    result.append(NSRange(location: current.start, length: end - current.start)); fence = nil
                }
            } else if let character = delimiter.first { fence = (character, delimiter.count, match.range.location) }
        }
        if let fence { result.append(NSRange(location: fence.start, length: string.length - fence.start)) }
        // Protect complete and unfinished inline code while it is being typed.
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            guard units[index] == 96, !result.contains(where: { NSLocationInRange(index, $0) }) else { index += 1; continue }
            let start = index
            while index < units.count, units[index] == 96 { index += 1 }
            let count = index - start
            var cursor = index
            var end = units.count
            while cursor < units.count {
                if units[cursor] == 10 || units[cursor] == 13 { end = cursor; break }
                if units[cursor] == 96 {
                    let run = cursor
                    while cursor < units.count, units[cursor] == 96 { cursor += 1 }
                    if cursor - run == count { end = cursor; break }
                } else { cursor += 1 }
            }
            result.append(NSRange(location: start, length: end - start)); index = max(index, end)
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            result += detector.matches(in: text, range: full).map(\.range)
        }
        result += matches(#"(?i)\b(?:https?|ftp|file|ssh|git)://[^\s<>]+|\bwww\.[^\s<>]+|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}"#).map(\.range)
        for match in matches(#"\S+"#) {
            let token = string.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ",;!?()<>\"'"))
            let identifier = token.contains(where: { "_/\\=$@#{}[]".contains($0) })
                || token.contains("::") || token.contains("->") || token.contains("=>")
                || token.range(of: #"[A-Za-z0-9]\.[A-Za-z0-9]|[A-Za-z]:[0-9]|[0-9]"#, options: .regularExpression) != nil
                || token.dropFirst().contains(where: \.isUppercase)
            if identifier { result.append(match.range) }
        }
        return result
    }
    static func protectsCaret(_ location: Int, in text: String) -> Bool {
        ranges(in: text).contains { location >= $0.location && location <= NSMaxRange($0) }
    }
    static func prose(in text: String, excluding ranges: [NSRange]) -> String {
        let copy = NSMutableString(string: text)
        for range in ranges.sorted(by: { $0.location > $1.location }) where valid(range, length: copy.length) {
            copy.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
        }
        return copy as String
    }
}

enum SpellingSelection {
    static func map(_ selection: NSRange, through edits: [SpellingEdit]) -> NSRange {
        guard SpellingProtection.valid(selection, length: Int.max) else { return NSRange(location: 0, length: 0) }
        func position(_ value: Int) -> Int {
            var shift = 0
            for edit in edits.sorted(by: { $0.range.location < $1.range.location }) {
                if value <= edit.range.location { break }
                let count = edit.replacement.utf16.count
                if value >= NSMaxRange(edit.range) { shift += count - edit.range.length }
                else { return edit.range.location + shift + min(value - edit.range.location, count) }
            }
            return max(0, value + shift)
        }
        let start = position(selection.location)
        let end = position(NSMaxRange(selection))
        return NSRange(location: start, length: max(0, end - start))
    }
}
