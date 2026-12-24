import Foundation

struct ResearchSource: Codable, Equatable, Identifiable, Sendable {
    var id: URL { url }
    let title: String
    let url: URL

    /// Check archived links again at display time. Search results are never
    /// followed by the tool. Only an explicit click in Atlas opens one.
    var publicURL: URL? {
        guard let safe = MarkdownInline.safeLink(url), let host = safe.host?.lowercased(),
              safe.absoluteString.utf8.count <= 2_048, safe.port == nil,
              host.contains("."), !host.contains(":"), !host.contains("%"),
              let suffix = host.split(separator: ".").last, suffix.count >= 2,
              suffix.first?.isLetter == true,
              !["local", "internal", "localhost", "home", "lan", "invalid", "onion", "arpa"].contains(String(suffix)),
              !host.hasSuffix("."), !host.hasPrefix("."),
              !AtlasSearchQuery.looksSensitive(safe.absoluteString) else { return nil }
        return safe
    }
}

struct AtlasSearchHit: Sendable, Equatable {
    let source: ResearchSource
    let excerpt: String
    // Public README passages stay in memory for this lookup only. The
    // private research question is matched here and never sent to GitHub.
    var passages: [String] = []

    init?(title: String, url: URL?, excerpt: String, limit: Int = 720) {
        guard let url else { return nil }
        source = .init(title: Self.clean(title, limit: 168), url: url)
        guard source.publicURL != nil, !source.title.isEmpty else { return nil }
        self.excerpt = Self.clean(excerpt, limit: limit)
    }

    static func clean(_ input: String, limit: Int) -> String {
        let bounded = AppleTextBudget.prefix(input, bytes: limit * 4)
        let plain = bounded.contains("<")
            ? bounded.replacingOccurrences(of: #"<[^<>]{0,512}>"#, with: "", options: .regularExpression)
            : bounded
        let decoded = plain.contains("&") ? BookmarkHTMLParser.decodeEntities(plain) : plain
        let words = decoded.unicodeScalars.split { scalar in
            scalar.properties.isWhitespace || scalar.properties.generalCategory == .control ||
                scalar.properties.generalCategory == .format
        }
        return AppleTextBudget.prefix(words.map(String.init).joined(separator: " "), bytes: limit)
    }
}

enum AtlasSearchQuery {
    // Chat, browser navigation, memory matching and result links all use this
    // check, often several times in one UI event. Compile it once.
    private static let sensitive = try! NSRegularExpression(pattern: #"(?i)(?:gsk_|sk-(?:proj-)?|gh[pousr]_|github_pat_)[\w-]{12,}|(?:password|api[_-]?key|authorization|token|secret|sessionid|cookie)\s*[:=]|bearer\s+\S{8,}|-----BEGIN [\w ]*PRIVATE KEY-----"#)
    static func looksSensitive(_ value: String) -> Bool {
        sensitive.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil
    }

    static func validate(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 256, !text.contains(where: \.isNewline) else {
            throw AssistantError.api("Enter short public search terms in the keywords field, up to 256 bytes on one line.")
        }
        guard !looksSensitive(text),
              text.range(of: #"(?i)\b(?:file|data|javascript):|https?://\S*[?@#]|\S+@\S+\.\S+|(?:^|\s)(?:localhost|127\.0\.0\.1)(?:$|[:/\s])"#, options: .regularExpression) == nil else {
            throw AssistantError.api("These terms may contain private information. Enter public keywords before searching.")
        }
        return text
    }

    static func repository(_ text: String) -> String? {
        guard text.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/[a-zA-Z0-9_.-]{1,100}$"#, options: .regularExpression) != nil,
              !text.hasSuffix("/."), !text.hasSuffix("/..") else { return nil }
        return text
    }
}

protocol AtlasSearchProviding: Sendable {
    func search(tool: AtlasResearchTool, query: String) async throws -> [AtlasSearchHit]
    func articleExtract(title: String) async throws -> String
}

extension AtlasSearchProviding {
    func articleExtract(title: String) async throws -> String { throw AssistantError.incompleteStream }
}

/// One explicit query to one named provider. There are no model-supplied
/// destinations, cookies, credentials, user browser state or automatic retries.
struct AtlasSearchService: AtlasSearchProviding {
    var testProtocol: URLProtocol.Type? = nil
    static let maxResponseBytes = 384 * 1_024

    static func request(tool: AtlasResearchTool, query: String) throws -> URLRequest {
        let query = try AtlasSearchQuery.validate(query)
        var components = URLComponents()
        components.scheme = "https"
        var items: [URLQueryItem] = [.init(name: "q", value: query)]
        var accept = "application/json"
        switch tool {
        case .web:
            components.host = "html.duckduckgo.com"
            components.path = "/html/"
            accept = "text/html"
        case .github:
            components.host = "api.github.com"
            if let repository = AtlasSearchQuery.repository(query) {
                components.path = "/repos/\(repository)/readme"
                items = []
                accept = "application/vnd.github.raw+json"
            } else {
                components.path = "/search/repositories"
                items.append(.init(name: "per_page", value: "5"))
                accept = "application/vnd.github+json"
            }
        case .wikipedia:
            components.host = "en.wikipedia.org"
            components.path = "/w/rest.php/v1/search/page"
            items.append(.init(name: "limit", value: "5"))
        default: throw AssistantError.api("Choose a search tool first.")
        }
        if !items.isEmpty {
            components.queryItems = items
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw AssistantError.api("Invalid search terms.") }
        var request = URLRequest(url: url)
        request.setValue("AtlasBrowser/0.21 (interactive public search)", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    func search(tool: AtlasResearchTool, query: String) async throws -> [AtlasSearchHit] {
        let query = try AtlasSearchQuery.validate(query)
        let request = try Self.request(tool: tool, query: query)
        let data = try await fetch(request, tool: tool)
        do { return try Self.parse(tool: tool, query: query, data: data) }
        catch is CancellationError { throw CancellationError() }
        catch let error as AssistantError { throw error }
        catch { throw AssistantError.api("Couldn’t read results from \(tool.service). Try different keywords.") }
    }

    static func articleRequest(title: String) throws -> URLRequest {
        let title = try AtlasSearchQuery.validate(title)
        guard !title.contains("|"), !title.contains(":") else { throw AssistantError.incompleteStream }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "en.wikipedia.org"
        parts.path = "/w/api.php"
        parts.queryItems = [
            .init(name: "action", value: "query"), .init(name: "prop", value: "extracts"),
            .init(name: "explaintext", value: "1"), .init(name: "exchars", value: "3400"),
            .init(name: "format", value: "json"), .init(name: "formatversion", value: "2"),
            .init(name: "titles", value: title)
        ]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw AssistantError.incompleteStream }
        var request = URLRequest(url: url)
        request.setValue("AtlasBrowser/0.21 (interactive public search)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    func articleExtract(title: String) async throws -> String {
        struct Article: Decodable {
            struct Query: Decodable {
                struct Page: Decodable { let extract: String }
                let pages: [Page]
            }
            let query: Query
        }
        let data = try await fetch(Self.articleRequest(title: title), tool: .wikipedia)
        let result = try JSONDecoder().decode(Article.self, from: data)
        guard let text = result.query.pages.first?.extract, !text.isEmpty else { throw AssistantError.incompleteStream }
        return AtlasSearchHit.clean(text, limit: 3_800)
    }

    #if os(macOS)
    func failedWorkflow(_ repository: String) async throws -> AtlasSearchHit {
        let runs = try DotWorkflowFailure.request(repository: repository)
        let run = try DotWorkflowFailure.latest(try await fetch(runs, tool: .github))
        let jobs = try DotWorkflowFailure.request(repository: repository, runID: run)
        return try DotWorkflowFailure.report(repository: repository, runID: run, data: try await fetch(jobs, tool: .github))
    }
    #endif

    private func fetch(_ request: URLRequest, tool: AtlasResearchTool) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        #if os(macOS)
        AtlasMesh.current.configure(config, for: .agent)
        #endif
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        if let testProtocol { config.protocolClasses = [testProtocol] }
        try Task.checkCancellation()
        let (responses, sink) = AsyncThrowingStream<Data, Error>.makeStream()
        let receiver = SearchResponseReceiver(tool: tool, url: request.url, sink: sink)
        let session = URLSession(configuration: config, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let task = session.dataTask(with: request)
            task.resume()
            var iterator = responses.makeAsyncIterator()
            let data = try await iterator.next()
            try Task.checkCancellation()
            guard let data else { throw AssistantError.incompleteStream }
            return data
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let safe = error as? AssistantError { throw safe }
            throw AssistantError.api("Couldn’t read results from \(tool.service). Check your connection or try another tool.")
        }
    }

    static func parse(tool: AtlasResearchTool, query: String, data: Data) throws -> [AtlasSearchHit] {
        try Task.checkCancellation()
        guard data.count <= maxResponseBytes else { throw AssistantError.incompleteStream }
        switch tool {
        case .web: return try DuckDuckGoResults.parse(String(decoding: data, as: UTF8.self))
        case .github:
            if let repo = AtlasSearchQuery.repository(query) {
                guard let readme = String(data: data, encoding: .utf8), !readme.isEmpty else {
                    throw AssistantError.api("This repository doesn’t have a readable README.")
                }
                let text = Self.readmeExcerpt(readme)
                guard var result = AtlasSearchHit(title: "\(repo) · README", url: URL(string: "https://github.com/\(repo)#readme"),
                                                  excerpt: text, limit: 3_800), !result.excerpt.isEmpty else {
                    throw AssistantError.api("This repository doesn’t have a readable README.")
                }
                result.passages = ResearchPassages.split(text)
                return [result]
            }
            struct Repositories: Decodable {
                struct Repository: Decodable {
                    var full_name: String
                    var description: String?
                    var stargazers_count: Int
                    var language: String?
                    var pushed_at: String?
                }
                var items: [Repository]
            }
            return try JSONDecoder().decode(Repositories.self, from: data).items.prefix(5).compactMap { repo in
                guard let name = AtlasSearchQuery.repository(repo.full_name) else { return nil }
                let info: [String?] = [repo.language, "\(repo.stargazers_count) stars", repo.pushed_at.map { "pushed " + String($0.prefix(10)) }, repo.description]
                return AtlasSearchHit(title: name, url: URL(string: "https://github.com/" + name),
                                      excerpt: info.compactMap { $0 }.joined(separator: " · "))
            }
        case .wikipedia:
            struct Results: Decodable {
                struct Page: Decodable { var key: String; var title: String; var excerpt: String?; var description: String? }
                var pages: [Page]
            }
            return try JSONDecoder().decode(Results.self, from: data).pages.prefix(5).compactMap { page in
                var parts = URLComponents()
                parts.scheme = "https"; parts.host = "en.wikipedia.org"; parts.path = "/wiki/" + page.key
                return AtlasSearchHit(title: page.title, url: parts.url, excerpt: page.excerpt ?? page.description ?? "")
            }
        default: throw AssistantError.api("Unsupported search tool.")
        }
    }

    // Skip build badges and link destinations so they don't crowd out the
    // project's actual description. Only public README text enters the prompt.
    private static func readmeExcerpt(_ input: String) -> String {
        AppleTextBudget.prefix(input, bytes: 32_000)
            .replacingOccurrences(of: #"!\[[^\]\n]{0,250}\]\([^\)\n]{0,1500}\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]\n]{0,250})\]\([^\)\n]{0,1500}\)"#, with: "$1", options: .regularExpression)
    }
}

/// The session supplies a serial delegate queue. Only that queue accesses
/// the response buffer. Receive whole chunks instead of awaiting every byte.
/// Cancellation ends the stream wait and the caller tears down the session.
private final class SearchResponseReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let tool: AtlasResearchTool
    private let url: URL?
    private let sink: AsyncThrowingStream<Data, Error>.Continuation
    private var data = Data()
    private var accepted = false
    private let tooLarge = AssistantError.api("This result is too large. Try more specific keywords.")

    init(tool: AtlasResearchTool, url: URL?, sink: AsyncThrowingStream<Data, Error>.Continuation) {
        self.tool = tool
        self.url = url
        self.sink = sink
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        func reject(_ error: AssistantError) {
            sink.finish(throwing: error)
            completionHandler(.cancel)
        }
        guard let http = response as? HTTPURLResponse, http.url == url else { return reject(.incompleteStream) }
        switch http.statusCode {
        case 200: break
        case 403, 429, 202:
            return reject(.api("\(tool.service) limited this search. Try again later or choose another tool."))
        case 404 where tool == .github:
            return reject(.api("GitHub couldn’t find a public README for this repository."))
        default: return reject(.api("\(tool.service) couldn’t return results. Try again later."))
        }
        guard http.expectedContentLength <= AtlasSearchService.maxResponseBytes else { return reject(tooLarge) }
        accepted = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= AtlasSearchService.maxResponseBytes - data.count else {
            sink.finish(throwing: tooLarge)
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { sink.finish(throwing: error); return }
        guard accepted else { sink.finish(throwing: AssistantError.incompleteStream); return }
        sink.yield(data)
        sink.finish()
    }
}

/// Read only the organic result anchors in the non-JavaScript results page.
/// No WebKit, scripts, trackers, ad requests or follow-up fetches are involved.
private enum DuckDuckGoResults {
    static func parse(_ html: String) throws -> [AtlasSearchHit] {
        guard !html.contains("challenge-form"), !html.contains("anomaly-modal") else {
            throw AssistantError.api("DuckDuckGo requires a browser check. Try another tool or search in a tab.")
        }
        // Search a single buffer with a forward cursor. Bridging the entire
        // remaining Substring to Foundation for every tag can become quadratic.
        let input = html as NSString
        var cursor = 0
        func find(_ marker: String, from start: Int) -> NSRange? {
            let range = input.range(of: marker, options: [.literal, .caseInsensitive],
                                    range: NSRange(location: start, length: input.length - start))
            return range.location == NSNotFound ? nil : range
        }
        var results: [AtlasSearchHit] = []
        var seen = Set<String>()
        var pending: (String, URL)?
        while results.count < 5, let start = find("<a ", from: cursor) {
            try Task.checkCancellation()
            let tagStart = NSMaxRange(start)
            guard let end = find(">", from: tagStart), let close = find("</a>", from: NSMaxRange(end)) else { break }
            cursor = NSMaxRange(close)
            let length = end.location - tagStart
            guard length <= 8_192 else { continue }
            let tag = input.substring(with: NSRange(location: tagStart, length: length))
            guard tag.utf8.count <= 8_192, tag.contains("result__") else { continue }
            let body = input.substring(with: NSRange(location: NSMaxRange(end), length: close.location - NSMaxRange(end)))
            if tag.contains("result__a") {
                pending = nil
                if let url = destination(tag) { pending = (body, url) }
            } else if tag.contains("result__snippet"), let (title, url) = pending {
                pending = nil
                guard destination(tag).map({ $0 == url }) ?? true,
                      let hit = AtlasSearchHit(title: title, url: url, excerpt: body),
                      seen.insert(url.absoluteString).inserted else { continue }
                results.append(hit)
            }
        }
        return results
    }

    private static func destination(_ tag: String) -> URL? {
        guard let match = tag.range(of: #"(?i)\bhref\s*=\s*["']"#, options: .regularExpression),
              let quote = tag[match].last, let end = tag[match.upperBound...].firstIndex(of: quote) else { return nil }
        let raw = String(tag[match.upperBound..<end])
        let href = raw.contains("&") ? BookmarkHTMLParser.decodeEntities(raw) : raw
        guard let parts = URLComponents(string: href.hasPrefix("//") ? "https:" + href : href) else { return nil }
        var direct = parts.url
        if let host = parts.host?.lowercased(), host == "duckduckgo.com" || host.hasSuffix(".duckduckgo.com") {
            guard parts.path == "/l/", let decoded = parts.queryItems?.first(where: { $0.name == "uddg" })?.value else { return nil }
            direct = URL(string: decoded)
        }
        guard let url = direct, let host = url.host?.lowercased(),
              host != "duckduckgo.com", !host.hasSuffix(".duckduckgo.com"), host != "bing.com" || url.path != "/aclick" else { return nil }
        return url
    }
}
