import Foundation

/// Only the user's plain chat input enters this parser. Never dispatch a
/// memory command from an assistant reply, pasted tool output or web page.
enum DotMemoryCommand: Equatable {
    case save(String)
    case forget(String)
    case review

    static func parse(_ prompt: String) -> Self? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 6_000 else { return nil }
        var value = text.replacingOccurrences(
            of: #"^(?:(?:can|could|would) you (?:please )?|please )"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        let request = value != text
        if request && value.hasSuffix("?") {
            guard value.range(of: #"^remember (?!that |this[: ,]|i |my .+ is )"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            value.removeLast()
        }
        let key = normalized(value)
        if ["what do you remember", "what do you remember about me", "what do you know about me",
            "what have you saved about me", "show memories", "show my memories", "list my memories",
            "show saved memories", "manage memories", "forget everything about me", "forget all memories",
            "forget all my memories", "clear my memories", "clear all memories"].contains(key) { return .review }
        if value.lowercased().hasPrefix("forget "), key != "forget it" {
            let target = value.dropFirst(7).replacingOccurrences(of: #"^(?:(?:about|that) |the memory (?:about |that )?)"#,
                with: "", options: [.regularExpression, .caseInsensitive])
            return .forget(target)
        }
        guard let prefix = value.range(of: #"^(?:remember(?: that| this)?|save (?:this )?(?:to|in) (?:your )?memory|make a (?:mental )?note that)[: ,]+"#,
                                       options: [.regularExpression, .caseInsensitive]) else { return nil }
        let fact = String(value[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty, !fact.lowercased().hasPrefix("to "), !fact.hasSuffix("?") else { return nil }
        return .save(fact)
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "favourite", with: "favorite")
            .replacingOccurrences(of: "colour", with: "color")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
    }

    static func matches(_ note: String, target: String) -> Bool {
        let key = normalized(target)
        guard key.count >= 3 else { return false }
        let topic = DotMemoryLearning.topic(for: note)
        if (key == "my name" && topic == "name") || (["my city", "where i live"].contains(key) && topic == "city") { return true }
        let term = NSRegularExpression.escapedPattern(for: key)
        return normalized(note).range(of: #"(?<![\p{L}\p{N}])"# + term + #"(?![\p{L}\p{N}])"#, options: .regularExpression) != nil
    }
}

struct DotMemoryChange: Identifiable {
    let id = UUID()
    let saved: DotMemory
    let previous: DotMemory?
    let position: Int
}

struct DotMemoryContext {
    let revision: UUID
    let provider: AssistantProvider
    let credential: UUID?
    let notes: [String]
    let canLearn: Bool
}
