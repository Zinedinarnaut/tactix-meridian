import Foundation

/// Only the read-only subset of the Pi's Chromium POST protocol. No key,
/// pointer, script, form, or model-selected URL can be supplied to this reader.
struct DotSkillBrowserCommand: Sendable {
    enum Operation: String, Sendable { case navigate, snapshot, read }
    let op: Operation
    let session: UUID
    var url: URL?

    func payload() throws -> Data {
        var fields = ["op": op.rawValue, "session": session.uuidString.lowercased()]
        if op == .navigate {
            guard let url, DotSkillBrowserPage.allowed(url) else { throw DotBrowserFailure.blocked }
            fields["url"] = url.absoluteString
        } else if url != nil { throw DotBrowserFailure.blocked }
        return try JSONEncoder().encode(fields)
    }
}

/// Ignore image data. Only the bounded innerText excerpt is used by skills.
struct DotSkillBrowserFrame: Decodable, Sendable {
    let session: UUID
    var url: URL?
    var title: String?
    var loading: Bool?
    var text: String?
    var error: DotBrowserFailure?
}

struct DotSkillBrowserPage: Sendable {
    let url: URL
    let title: String
    let text: String

    /// Suggestions only. The user must review each new destination separately.
    /// The cloud reader provides rendered text and does not expose DOM hrefs.
    var links: [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var links: [URL] = []
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let candidate = match.url, Self.allowed(candidate), candidate != url,
                  !links.contains(candidate) else { continue }
            links.append(candidate)
            if links.count == 8 { break }
        }
        return links
    }

    static func allowed(_ url: URL) -> Bool {
        guard DotBrowserPolicy.allowed(url), let host = url.host?.lowercased(), host.utf8.count <= 253,
              ![".localdomain", ".test", ".example", ".corp", ".intranet", ".ts.net"].contains(where: host.hasSuffix),
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]+)$"#,
                         options: .regularExpression) != nil else { return false }
        return true
    }

    @MainActor static func read(_ destination: URL, session: UUID,
                                exchange: (DotSkillBrowserCommand) async throws -> DotSkillBrowserFrame) async throws -> Self {
        guard allowed(destination) else { throw DotBrowserFailure.blocked }
        func step(_ op: DotSkillBrowserCommand.Operation) async throws -> DotSkillBrowserFrame {
            try Task.checkCancellation()
            let frame = try await exchange(.init(op: op, session: session, url: op == .navigate ? destination : nil))
            try Task.checkCancellation()
            guard frame.session == session else { throw CTOSAccountError.invalidResponse }
            if let error = frame.error { throw error }
            guard frame.loading != nil, (frame.title?.utf8.count ?? 0) <= 2048,
                  (frame.text?.utf8.count ?? 0) <= 3600, op == .read || frame.text == nil else {
                throw CTOSAccountError.invalidResponse
            }
            if let final = frame.url {
                guard allowed(final), final.host?.lowercased() == destination.host?.lowercased() else {
                    throw AssistantError.api("The site redirected elsewhere. Review the final public address before reading it.")
                }
            }
            return frame
        }

        var frame = try await step(.navigate)
        // The broker waits up to 1.55s for rendering on each snapshot.
        // Never replay navigation or feed a partial load to the model.
        for _ in 0..<3 where frame.loading == true {
            frame = try await step(.snapshot)
        }
        guard frame.loading == false, let final = frame.url else {
            throw AssistantError.api("The browser couldn’t finish loading this page. Try a direct article link.")
        }
        let page = try await step(.read)
        guard page.loading == false, page.url == final else {
            throw AssistantError.api("The page changed during the read. Review the address and try again.")
        }
        guard let text = page.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw AssistantError.api("No readable text. The cloud reader can’t run site scripts. Open the interactive browser to view this page.")
        }
        let title = page.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !AtlasSearchQuery.looksSensitive(text), !AtlasSearchQuery.looksSensitive(title) else {
            throw AssistantError.api("The page may contain credentials. Its contents weren’t attached.")
        }
        return Self(url: final, title: title.isEmpty ? (final.host ?? "Cloud browser") : String(title.prefix(160)), text: text)
    }
}
