import Foundation

/// Only a message UUID and a closed set of events can cross the Pi socket.
/// The Pi echo confirms receipt of metadata, never that Dot read a message.
struct DotSignal: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case read, viewed, like, love, laugh, wow, celebrate, support

        var emoji: String? {
            switch self {
            case .read, .viewed: nil
            case .like: "👍"
            case .love: "❤️"
            case .laugh: "😂"
            case .wow: "😮"
            case .celebrate: "🎉"
            case .support: "🫂"
            }
        }
    }
    let id: UUID
    let kind: Kind
}

/// Only ordinary text chats get this instruction. Ignore malformed or
/// unsupported markers. Partial markers stay hidden while the model streams.
enum DotReaction {
    static let hint = "For a clear personal moment only, optionally start with one line [[like]], [[love]], [[laugh]], [[wow]], [[celebrate]] or [[support]]. Skip tasks, questions, sensitive topics and mixed emotions.\n"

    static func allows(_ preferences: String) -> Bool {
        preferences.range(of: #"(?i)\b(?:no|never|without|avoid|skip|disable|stop|don['’]t|do not)\b.{0,36}\b(?:emojis?|reactions?|react(?:ing)?)\b|\b(?:reactions?|emojis?)\s+(?:off|disabled)\b"#,
                          options: .regularExpression) == nil
    }

    /// Decide once, after a successful ordinary chat. A model hint can refine
    /// an unambiguous cue but cannot turn a request or distress into applause.
    static func automatic(for text: String, proposed: DotSignal.Kind? = nil,
                          previous: DotSignal.Kind? = nil) -> DotSignal.Kind? {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, message.utf8.count <= 260, !message.contains(where: \.isNewline),
              !AtlasSearchQuery.looksSensitive(message) else { return nil }
        let value = message.lowercased().replacingOccurrences(of: "’", with: "'")
        func has(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        guard !has(#"[?@=<>{}\[\]`]|://|\d{6}|\b(?:password|private|secret|bank|token|account|medical|diagnos\w*|cancer|hospital|death|died|dead|passed away|grief|suicid\w*|hurt|abuse|overdose|lost|fired|laid off)\b"#),
              !has(#"\b(?:not|never|no|hardly|barely|but|except|unless|if|wish|failed|failure|broke|broken|crash\w*|error|wrong|hate|sarcas\w*|kidding|jk|actually bad|still doesn't|can't|won't|don't|didn't|doesn't|couldn't|isn't|wasn't|haven't)\b"#),
              !has(#"\b(?:please|can you|could you|would you|help me|tell me|show me|explain|write|generate|search|translate|summari[sz]e|remind|schedule|reply|output|respond|react|emoji|reaction|code|debug)\b"#)
        else { return nil }

        let kind: DotSignal.Kind?
        if has(#"\b(?:rough day|hard day|tough day|feeling down|i(?:'m| am| feel) (?:so |really )?(?:overwhelmed|exhausted|lonely|sad|stressed|anxious|struggling))\b"#) {
            kind = .support
        } else if has(#"\b(?:(?:i|we) (?:just |finally )*(?:passed (?:my |the )?(?:exam|test|interview)|got (?:the |a )?(?:job|offer|promotion)|graduated|won|did it|made it|shipped|launched|got hired|got accepted|got in!|finished my (?:project|degree)|landed (?:the|a) (?:job|role))|it finally works|finally (?:fixed|finished|shipped|did) it|we're live)\b"#) {
            kind = .celebrate
        } else if has(#"^(?:lol+|lmao+|lmfao+|rofl|(?:ha){2,}|😂|🤣)[! .😂🤣]*$|\b(?:that's hilarious|made me laugh|cracked me up|too funny)\b"#) {
            kind = .laugh
        } else if has(#"\b(?:i (?:really |absolutely )?love (?:this|that|it)|love this|love it|you're the best|thanks so much|you made my day|you nailed it|this is incredible)\b|^[❤️💕]+$"#) {
            kind = .love
        } else if has(#"^(?:oh |okay |ok )?(?:wow+|woah|whoa|holy moly|that's incredible|that's amazing)(?:[!., ]+|$)"#) {
            kind = .wow
        } else if has(#"^(?:(?:ok|okay|perfect|nice|awesome|great)[, ]+)?(?:thanks|thank you|cheers|perfect|looks good|sounds good|great job|well done|nice work|that worked|that works)(?: (?:mate|dude|bro|so much|a lot|again))?[!. ,👍🙏]*$"#) {
            kind = .like
        } else if proposed == .celebrate && has(#"\b(?:milestone|proud of myself|big news|first release|dream job)\b"#) {
            kind = .celebrate
        } else if proposed == .support && has(#"\b(?:tough time|rough week|hard week|need a break|felt overwhelmed)\b"#) {
            kind = .support
        } else { kind = nil }
        return kind == previous ? nil : kind
    }
    private static let markers: [(String, DotSignal.Kind)] = DotSignal.Kind.allCases.compactMap { kind in
        guard kind.emoji != nil else { return nil }
        return ("[[\(kind.rawValue)]]", kind)
    }

    static func extract(_ text: String, streaming: Bool = false) -> (body: String, kind: DotSignal.Kind?) {
        guard text.hasPrefix("[") else { return (text, nil) }
        for (marker, kind) in markers {
            if streaming && marker.hasPrefix(text) { return ("", nil) }
            guard text.hasPrefix(marker) else { continue }
            let rest = text.dropFirst(marker.count)
            guard let first = rest.first, first.isNewline else { break }
            let body = rest.drop(while: \.isNewline)
            guard !body.isEmpty || streaming else { break }
            return (String(body), kind)
        }
        return (text, nil)
    }
}

struct DotReceipt: Codable, Sendable {
    var readAt: Date?
    var reaction: DotSignal.Kind?
}

/// A short-lived, account-authenticated, metadata-only connection. No
/// redirects, cookies, request cache or durable queue. Chat never waits for it.
final class DotReceiptSocket: Sendable {
    private let session: URLSession
    private let socket: URLSessionWebSocketTask

    init(request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        AtlasMesh.current.configure(config, for: .dot)
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        session = URLSession(configuration: config, delegate: CTOSAccountRedirectDelegate(), delegateQueue: nil)
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 256
    }

    deinit { cancel() }

    func connect() async throws {
        socket.resume()
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            cancel()
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            do {
                try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
                    socket.sendPing { error in
                        if let error { ready.resume(throwing: error) }
                        else { ready.resume() }
                    }
                }
                try Task.checkCancellation()
            } catch {
                let status = (socket.response as? HTTPURLResponse)?.statusCode
                cancel()
                try Task.checkCancellation()
                if status == 401 { throw CTOSAccountError.unauthorized }
                throw error
            }
        } onCancel: { self.cancel() }
    }

    func cancel() {
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    func send(_ event: DotSignal) async throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func next() async throws -> DotSignal {
        let message = try await socket.receive()
        guard case .string(let text) = message, text.utf8.count <= 256 else { throw CTOSAccountError.invalidResponse }
        return try JSONDecoder().decode(DotSignal.self, from: Data(text.utf8))
    }
}
