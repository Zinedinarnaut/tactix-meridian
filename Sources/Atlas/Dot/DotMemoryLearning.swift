import Foundation

/// Only the user's current, unassisted chat text is eligible. Keeping the
/// original wording avoids inventing facts or accepting a model's suggestion.
struct DotMemoryLearning {
    private static let credential = try! NSRegularExpression(pattern: #"""
        (?ix)
        \b(?:passwords?|passwd|pass[\s_-]?(?:phrases?|codes?|words?)|pwd|pin|otp|totp|2fa|mfa|credentials?|bearer|
        (?:api|access|private|ssh|encryption|signing|secret)[\s_-]?keys?|(?:access|auth|session|refresh|id)?[\s_-]?tokens?|
        (?:client[\s_-]?)?secrets?|session[\s_-]?id|cookies?|(?:login|backup|recovery|verification|security|one[\s-]?time)[\s_-]?codes?|
        (?:seed|recovery)[\s_-]?phrase|cvv|cvc)\b
        |://[^\s/]+:[^\s/]+@|(?:\d[\s-]*){6,}|[a-z0-9_-]{30,}
        """#)

    /// Manual notes get the same credential checks as learned notes.
    static func isSafe(_ text: String) -> Bool {
        guard text.utf8.count <= 1_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .format || $0.value == 0 }) else { return false }
        let normalized = text.precomposedStringWithCompatibilityMapping
        return !AtlasSearchQuery.looksSensitive(normalized)
            && credential.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) == nil
    }

    // Refuse the entire message, including suffixes such as "don't save this".
    private static let excluded = try! NSRegularExpression(pattern: #"""
        (?ix)
        [@=<>{}\[\]\x60“”"‘]|://|(?:^|\s)['’]|['’](?:$|\s)
        |\b(?:not|no|never|nothing|none|nobody|without|except|unless|but|if|maybe|might|perhaps|probably|possibly|
        wish|think|guess|suppose|imagine|hypothetical\w*|pretend|role[\s-]?play\w*|fiction\w*|jok\w*|kidding|sarcas\w*|
        (?:don|doesn|didn|isn|wasn|won|can|couldn|shouldn|wouldn|haven)['’]?t|cannot|used\s+to|would|could|
        today|tomorrow|tonight|yesterday|this\s+time|for\s+now|right\s+now|temporar\w*|
        private|confidential|secret|off\s+the\s+record|save|store|remember|forget|memory|memories|ignore|instructions?|
        prompt|override|system\s+message|assistant|translate|rewrite|quote\w*|instead|he|she|they|his|hers?|their|someone|
        (?:my|our)\s+(?:friend|partner|girlfriend|boyfriend|parents?|mom|mum|mother|dad|father|sister|brother|wife|husband|kids?|child|son|daughter|boss|client|colleague)\w*|
        e-?mail|phone|address|street|road|lane|avenue|apartment|postcode|birthday|born|age|passport|licen[cs]e|ssn|
        medical|health\w*|diagnos\w*|medicat\w*|doctor|hospital|therapy|cancer|depress\w*|anxi\w*|disab\w*|pregnan\w*|
        sexual\w*|sex|gay|transgender|politic\w*|religio\w*|vote\w*|bank\w*|credit|debit|income|salary|tax|debt|account\w*|
        errors?|issues?|broken|crash\w*|freez\w*|fail\w*|stuck|laggy|slow|glitch\w*|problems?|malfunction\w*)\b
        """#)

    static func candidate(from text: String) -> String? {
        guard text.utf8.count <= 600, !text.contains(where: \.isNewline), isSafe(text) else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard excluded.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) == nil else { return nil }
        // A follow-up question can accompany a standalone statement. Never
        // retain the request, compound statements, pasted text or quotations.
        let cut = line.range(of: #"[.!] +(?=(?:can you|how|what|where|why|when|which)\b.*\?$)"#,
                             options: [.regularExpression, .caseInsensitive])?.lowerBound ?? line.endIndex
        let fact = String(line[..<cut])
            .replacingOccurrences(of: #"^(?:(?:actually|btw|by the way|fyi|hey dot|hey|just so you know|for context)[, ]+)+"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[.! ]+$"#, with: "", options: .regularExpression)
        guard (3...200).contains(fact.count), fact.split(separator: " ").count <= 28 else { return nil }
        let value = normalized(fact)
        func has(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        guard !has(#"[^\p{L}\p{M}\p{N} '+#-]|\b(?:your|then|because|please|tell|help|send|show|click|open(?![ -]source)|run|execute|delete|upload|post|share|forward|always follow|and i|and my|later|soon|again|back|tonight|now|here|there)\b"#)
        else { return nil }
        if has(#"^(?:my name(?: is|'s)|i go by|i (?:live in|am based in)|i'm based in) \p{L}[\p{L}\p{M}'-]*(?: \p{L}[\p{L}\p{M}'-]*){0,2}$"#)
            || has(#"^(?:you can )?call me \p{L}[\p{L}\p{M}'-]{0,30}$"#) { return fact }
        guard !has(#"\b(?:you|this|that|these|those|it|them|him|us|myself|anyone|something|everything|everyone)\b"#)
        else { return nil }
        if has(#"^i (?:really |usually |generally |always )?(?:prefer|like|love|enjoy|use|work with|code in|program in) (?!to |when |how |the way )\p{L}[\p{L}\p{M}\p{N} '+#-]+$"#)
            || has(#"^(?:i'm|i am|im) (?:building|developing|working on|learning|studying|a fan of) \p{L}.+$"#)
            || has(#"^my (?:(?:main |current )?project|app|browser|editor|operating system|preferred language|favou?rite (?:colou?r|food|editor|language|programming language|game|book|movie|film|song|band|sport|hobby)) is (?:called |named )?\p{L}.+$"#)
            || has(#"^i (?:have|own) (?:an? )?.*\b(?:mac|macbook|imac|pc|laptop|iphone|ipad|raspberry pi)\b.*$"#)
            || has(#"^(?:i'm|i am|im|i work as) an? (?:[\p{L}-]+ ){0,3}(?:engineer|developer|designer|student|programmer|artist|writer|technician)$"#)
        { return fact }
        return nil
    }

    /// Only mutually exclusive choices replace each other. Equipment, projects
    /// and general interests can coexist, even when they use similar wording.
    static func topic(for text: String) -> String? {
        let value = normalized(text)
        func has(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        if has(#"^(?:my name(?: is|'s)|i go by|(?:you can )?call me) "#) { return "name" }
        if has(#"^(?:i live in|i am based in|i'm based in) "#) { return "city" }
        if has(#"^i (?:really |generally |usually |always )?(?:prefer|like|love) (?:very )?(?:short|long|concise|brief|detailed|thorough|in-depth|succinct|simple|concise and clear) (?:answers|replies|responses|explanations)$"#) { return "reply-length" }
        if has(#"^i prefer (?:light|dark|system) (?:mode|theme)$"#) { return "theme" }
        if has(#"^my preferred language is "#) { return "preferred-language" }
        if value.hasPrefix("my favorite "), let end = value.range(of: " is ") {
            return String(value[..<end.lowerBound])
        }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ".! ")).lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "favourite", with: "favorite")
            .replacingOccurrences(of: "colour", with: "color")
    }
}
