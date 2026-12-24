import Foundation
import Testing
@testable import Atlas

@Suite("Independent Atlas search tools", .serialized)
struct AtlasSearchTests {
    @Test func groqFullWidthAndGroupedReferencesUseProviderURLs() throws {
        let one = try #require(URL(string: "https://github.com/one/one"))
        let two = try #require(URL(string: "https://github.com/two/two"))
        let five = try #require(URL(string: "https://github.com/five/five"))
        let rendered = MarkdownInline.attributed("🚀 Sources【1】【2】【5】, [1, 2] and ［5］. Missing 【4】 and `list【1】`",
                                                  citations: [one, two, nil, nil, five])
        #expect(rendered.runs.compactMap(\.link) == [one, two, five, one, two, five])
        #expect(String(rendered.characters).contains("【1】【2】【5】"))
    }

    @Test func citationsLinkToActualResultsAndIgnoreCodeOrInventedLinks() throws {
        let first = try #require(URL(string: "https://www.swift.org"))
        let second = try #require(URL(string: "https://github.com/swiftlang/swift"))
        let text = MarkdownInline.attributed("Swift [1] and [2], [1] again. [5] `x[2]` [extra](https://wrong.com/)",
                                             citations: [first, second])
        #expect(text.runs.compactMap(\.link) == [first, second, first])
        #expect(String(text.characters).contains("Swift [1]"))
        let plain = MarkdownInline.attributed("[ordinary](https://example.org)")
        #expect(plain.runs.first?.link?.host == "example.org")
    }

    @Test func searchUsesOnlyTheChosenKeywordsAndProvider() throws {
        let options = ResearchOptions(tool: .web, keywords: " C++ & Swift ", swarm: true)
        let terms = try #require(try options.validatedQuery(prompt: "My personal question", includesPage: false))
        let call = try AtlasSearchService.request(tool: .web, query: terms)
        let url = try #require(call.url)
        #expect(url.scheme == "https" && url.host == "html.duckduckgo.com")
        #expect(url.absoluteString.contains("C%2B%2B"))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "q", value: "C++ & Swift")])
        #expect(!call.httpShouldHandleCookies && call.httpBody == nil && call.httpMethod == "GET")
        for name in ["Cookie", "Referer", "Authorization"] { #expect(call.value(forHTTPHeaderField: name) == nil) }
        let git = try AtlasSearchService.request(tool: .github, query: "tools language:swift")
        #expect(git.url?.host == "api.github.com" && git.url?.path == "/search/repositories")
        let readme = try AtlasSearchService.request(tool: .github, query: "owner/project")
        #expect(readme.url?.absoluteString == "https://api.github.com/repos/owner/project/readme")
        #expect(readme.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
        let wiki = try AtlasSearchService.request(tool: .wikipedia, query: "sunsets")
        #expect(wiki.url?.host == "en.wikipedia.org")
        #expect(throws: AssistantError.self) { try AtlasSearchService.request(tool: .calculator, query: "1+2") }
        #expect(throws: AssistantError.self) { try AtlasSearchService.request(tool: .none, query: "1+2") }
    }

    @Test func privateOrMalformedInputStaysLocal() throws {
        for text in ["", "file:///private", "email@example.com", "https://user:pass@example.com", "Bearer fixture123",
                     "api_key=secret", "gsk_" + UUID().uuidString, "https://example.com/?code=xx",
                     "line\nline", String(repeating: "✈", count: 100)] {
            #expect(throws: AssistantError.self) { try AtlasSearchService.request(tool: .web, query: text) }
        }
        for text in ["did/..", "http://host", "repo/./name", "bad/repo?foo", "../name"] {
            #expect(AtlasSearchQuery.repository(text) == nil)
        }
        for url in ["file:///etc/", "data:text/html,test", "javascript:test", "https://name:pass@host.com", "http://127.0.0.1",
                    "http://localhost:8080", "https://host.internal", "https://localhost", "https://[::1]", "https://example.com/?token=123"] {
            #expect(AtlasSearchHit(title: "Fixture", url: URL(string: url), excerpt: "Text") == nil)
        }
    }

    @Test func searchMarkupIsInertUnwrappedAndNumberedOnlyOnce() throws {
        func item(_ href: String) -> String {
            """
            <a class="result__a" href="\(href)">Swift &amp; <i>more</i></a>
            <a href="\(href)" class="result__snippet">Read <b>this</b> &#x21; <img src='https://ignored.com/image.png'></a>
            """
        }
        let hit = item("//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.swift.org%2F&amp;rut=abc")
        let body = item("//duckduckgo.com/l/?uddg=https%3A%2F%2Fduckduckgo.com%2Fy.js") +
            item("javascript:evil") + hit + hit + item("https://swift.org/manual") + item("http://127.0.0.1/")
        let results = try AtlasSearchService.parse(tool: .web, query: "swift", data: Data(body.utf8))
        #expect(results.map(\.source.url.absoluteString) == ["https://www.swift.org/", "https://swift.org/manual"])
        #expect(results.first?.source.title == "Swift & more")
        #expect(results.first?.excerpt == "Read this !")
        #expect(throws: AssistantError.self) { try AtlasSearchService.parse(tool: .web, query: "swift", data: Data("challenge-form".utf8)) }
        #expect(throws: AssistantError.self) { try AtlasSearchService.parse(tool: .web, query: "swift", data: Data(repeating: 0, count: 400_000)) }
    }

    @Test func repositoryAndEncyclopediaLinksHaveFixedOrigins() throws {
        let git = #"{"items":[{"full_name":"user/app","language":"Swift","pushed_at":"2026-01-01T00:00:00Z","description":"An app","stargazers_count":3,"html_url":"https://wrong.com/"},{"full_name":"bad/..","stargazers_count":1}]}"#
        let hits = try AtlasSearchService.parse(tool: .github, query: "find", data: Data(git.utf8))
        #expect(hits.count == 1 && hits.first?.source.url.absoluteString == "https://github.com/user/app")
        #expect(hits.first?.excerpt == "Swift · 3 stars · pushed 2026-01-01 · An app")
        let readme = try AtlasSearchService.parse(tool: .github, query: "user/app", data: Data("# My app\nTry this.".utf8))
        #expect(readme.first?.source.url.absoluteString == "https://github.com/user/app#readme")
        #expect(readme.first?.excerpt == "# My app Try this.")
        let wiki = #"{"pages":[{"key":"Sample","title":"Sample","excerpt":"A <span>test</span>"}]}"#
        let pages = try AtlasSearchService.parse(tool: .wikipedia, query: "find", data: Data(wiki.utf8))
        #expect(pages.first?.source.url.absoluteString == "https://en.wikipedia.org/wiki/Sample")
        #expect(pages.first?.excerpt == "A test")
    }

    @Test func failuresDoNotEchoReplyBodiesOrRetryOrFollowLinks() async throws {
        let client = AtlasSearchService(testProtocol: AtlasSearchFixture.self)
        for status in [202, 301, 401, 403, 404, 429, 500, 200] {
            AtlasSearchFixture.reset(status: status)
            do {
                _ = try await client.search(tool: .github, query: "workspace")
                Issue.record("Unexpected result")
            } catch {
                #expect(!error.localizedDescription.contains("response-canary"))
                #expect(!error.localizedDescription.contains("workspace"))
            }
            #expect(AtlasSearchFixture.count == 1)
        }
    }

    @Test func streamedSearchHandlesSplitCharactersAndBoundsActualBytes() async throws {
        let service = AtlasSearchService(testProtocol: ChunkedSearchFixture.self)
        let hits = try await service.search(tool: .web, query: "split")
        #expect(hits.map(\.source.title) == ["Swift 🐦"])
        #expect(hits.first?.excerpt == "One & two")
        for query in ["oversized", "oversizedHeader"] {
            do {
                _ = try await service.search(tool: .web, query: query)
                Issue.record("Accepted a result larger than the response budget")
            } catch {
                #expect(error.localizedDescription.contains("too large"))
            }
        }
    }

    @Test func cancellingAStalledSearchStopsTheRequest() async throws {
        let service = AtlasSearchService(testProtocol: ChunkedSearchFixture.self)
        let task = Task { try await service.search(tool: .web, query: "wait") }
        defer { task.cancel() }
        for _ in 0..<200 where !ChunkedSearchFixture.started { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ChunkedSearchFixture.started)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        for _ in 0..<200 where !ChunkedSearchFixture.stopped { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ChunkedSearchFixture.stopped)
    }

    @Test func calculatorUsesDecimalPrecedenceAndNoCode() throws {
        for (expr, answer) in [("2 + 3 * 4", "14"), ("(48 + 12) × 15%", "9"), ("-5 + 10 ÷ 2", "0"),
                               ("0.1 + .2", "0.3"), ("2 * (5 - 2) / -4", "-1.5"), ("−2.5% × 100", "-2.5")] {
            #expect(try AtlasCalculator.calculate(expr) == answer)
        }
        for input in ["()", "1 / 0", "1 2", "1.2.3", "calc(10)", "x + 1", "3+4;quit", String(repeating: "(", count: 27) + "1"] {
            #expect(throws: AssistantError.self) { try AtlasCalculator.calculate(input) }
        }
    }
}

private final class AtlasSearchFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var calls = 0
    static var count: Int { lock.withLock { calls } }
    static func reset(status: Int) { lock.withLock { Self.status = status; calls = 0 } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = Self.lock.withLock { Self.calls += 1; return Self.status }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("response-canary".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class ChunkedSearchFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var waiting = false
    nonisolated(unsafe) private static var cancelled = false
    static var started: Bool { lock.withLock { waiting } }
    static var stopped: Bool { lock.withLock { cancelled } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let cap = AtlasSearchService.maxResponseBytes
        let query = request.url?.query
        let headers = query == "q=oversizedHeader" ? ["Content-Length": String(cap + 1)] : [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch query {
        case "q=wait":
            Self.lock.withLock { Self.waiting = true }
            return
        case "q=oversized":
            client?.urlProtocol(self, didLoad: Data(repeating: 32, count: cap))
            client?.urlProtocol(self, didLoad: Data([32]))
        default:
            let unrelated = String(repeating: "<a href='/index'>英</a>", count: 5_000)
            let result = """
            <A class='result__a' href='https://example.org/'>Swift 🐦</A>
            <a class='result__snippet'>One &amp; two</a>
            """
            client?.urlProtocol(self, didLoad: Data(unrelated.utf8))
            for byte in result.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        if request.url?.query == "q=wait" { Self.lock.withLock { Self.cancelled = true } }
    }
}
