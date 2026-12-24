import Foundation

/// Bounded, deterministic passage selection. Match locally so a relevant
/// feature list later in a README can outrank its setup instructions.
enum ResearchPassages {
    private static let stopWords: Set<String> = [
        "and", "are", "the", "what", "when", "where", "which", "why", "does", "that", "this", "with", "for",
        "from", "how", "into", "about", "would", "could", "can", "you", "your", "use", "using", "project", "repository"
    ]

    static func split(_ text: String) -> [String] {
        var result: [String] = []
        var heading = ""
        var fence: Character?
        for line in text.split(whereSeparator: \.isNewline).prefix(500) {
            guard result.count < 96 else { break }
            let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = raw.first, (marker == "\u{60}" || marker == "~"), raw.prefix(3) == String(repeating: marker, count: 3) {
                if fence == nil { fence = marker } else if fence == marker { fence = nil }
                continue
            }
            guard fence == nil else { continue }
            let clean = AtlasSearchHit.clean(raw, limit: 640)
            if clean.hasPrefix("#") {
                heading = AppleTextBudget.prefix(clean.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), bytes: 64)
                continue
            }
            guard clean.count >= 16, !clean.hasPrefix("<!--"), !clean.hasPrefix("http") else { continue }
            let content = clean.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .init(charactersIn: "-* "))
            if !content.isEmpty { result.append(heading.isEmpty ? content : "\(heading) · \(content)") }
        }
        return result
    }

    private static func words(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return Set(parts.filter { $0.count > 2 }.map { part in
            let term = String(part)
            return term.count > 4 && term.hasSuffix("s") ? String(term.dropLast()) : term
        }).subtracting(stopWords)
    }

    static func focus(_ result: AtlasSearchHit, question: String) -> String {
        guard !result.passages.isEmpty else { return result.excerpt }
        let terms = words(question).subtracting(words(result.source.title))
        guard !terms.isEmpty else { return result.excerpt }
        var selected: [(index: Int, score: Int, text: String)] = []
        for (index, passage) in result.passages.enumerated() {
            let common = terms.intersection(words(passage))
            if !common.isEmpty {
                selected.append((index, common.count, passage))
            }
        }
        guard !selected.isEmpty else { return result.excerpt }
        selected.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        var best = selected.prefix(6).map(\.text)
        if let intro = result.passages.first, !best.contains(intro) { best.insert(intro, at: min(2, best.count)) }
        return AppleTextBudget.prefix(best.joined(separator: " … "), bytes: 3_800)
    }
}
