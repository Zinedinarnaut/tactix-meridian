import Foundation

/// Plan every request before sending the first one. Even on cancellation or
/// a rate limit halfway through a draft, the original remains untouched.
enum CanvasRevisionEngine {
    static let maxCalls = 12

    private struct Part {
        let prompt: String
        var prefix = ""
        var suffix = ""
    }

    static func callCount(_ request: CanvasEditRequest, byteLimit: Int) throws -> Int {
        try plan(request, byteLimit: byteLimit).count
    }

    @MainActor static func generate(_ request: CanvasEditRequest, byteLimit: Int,
                                    send: @MainActor (String) async throws -> String) async throws -> String {
        let parts = try plan(request, byteLimit: byteLimit)
        var replacement = ""
        var review = [CanvasEditRequest.Feedback]()
        for part in parts {
            try Task.checkCancellation()
            let answer = try await send(part.prompt)
            try Task.checkCancellation()
            if parts.count == 1 { return answer }
            if request.review {
                let data = Data(CanvasEditRequest.unfence(answer).utf8)
                guard let items = try? JSONDecoder().decode([CanvasEditRequest.Feedback].self, from: data) else {
                    throw CanvasEditError.invalidReview
                }
                review.append(contentsOf: items.prefix(5))
            } else {
                let edited = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !edited.isEmpty else { throw CanvasEditError.empty }
                replacement += part.prefix + edited + part.suffix
            }
        }
        if request.review { return String(decoding: try JSONEncoder().encode(review), as: UTF8.self) }
        return replacement
    }

    private static func plan(_ request: CanvasEditRequest, byteLimit: Int) throws -> [Part] {
        let source = request.text
        guard byteLimit > 0, source.utf8.count <= maxCalls * byteLimit else { throw CanvasEditError.tooLong }
        if source.utf8.count <= byteLimit, let prompt = try? request.prompt(byteLimit: byteLimit) {
            return [Part(prompt: prompt)]
        }
        // Splitting a program can produce independently plausible fragments
        // that no longer compile together. Ask for a targeted selection instead.
        guard request.language == nil, request.targetLanguage == nil, !source.isEmpty,
              !source.contains("```"), !source.contains("~~~") else { throw CanvasEditError.tooLong }
        let base = try request.prompt(byteLimit: byteLimit, passage: "", before: "", after: "")
        let budget = byteLimit - base.utf8.count
        guard budget > 200 else { throw CanvasEditError.tooLong }
        var start = source.startIndex
        var parts = [Part]()
        while start < source.endIndex {
            guard parts.count < maxCalls else { throw CanvasEditError.tooLong }
            // Reserve room for context and count JSON escapes, not characters.
            var end = start
            var available = budget - min(180, budget / 6)
            while end < source.endIndex {
                let next = source.index(after: end)
                let character = source[end..<next]
                var required = character.utf8.count
                for byte in character.utf8 {
                    if byte < 32 { required += 5 }
                    else if byte == 34 || byte == 92 { required += 1 }
                }
                if required > available { break }
                available -= required
                end = next
            }
            if end < source.endIndex { end = try boundary(source[start..<end]) }
            guard end > start else { throw CanvasEditError.tooLong }
            let fragment = source[start..<end]
            let leading = fragment.prefix(while: \.isWhitespace)
            let raw = String(fragment).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { throw CanvasEditError.tooLong }
            let trailing = fragment.dropFirst(leading.count + raw.count)
            let preceding = String(source[..<start].suffix(160))
            let following = String(source[end...].prefix(160))
            let prompt = try request.prompt(byteLimit: byteLimit, passage: raw,
                                            before: String((request.before + preceding).suffix(160)),
                                            after: String((following + request.after).prefix(160)))
            parts.append(Part(prompt: prompt, prefix: String(leading), suffix: String(trailing)))
            start = end
        }
        return parts
    }

    private static func boundary(_ slice: Substring) throws -> String.Index {
        let tail = slice.dropFirst(slice.count / 3)
        if let paragraph = tail.lastIndex(where: \.isNewline) { return paragraph }
        if let sentence = tail.lastIndex(where: { ".!?。！？".contains($0) }) {
            let next = tail.index(after: sentence)
            if next < tail.endIndex, tail[next].isWhitespace { return next }
        }
        guard let space = tail.lastIndex(where: \.isWhitespace) else { throw CanvasEditError.tooLong }
        return space
    }
}
