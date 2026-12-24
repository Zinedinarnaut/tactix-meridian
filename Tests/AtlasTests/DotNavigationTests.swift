import Foundation
import Testing
@testable import Atlas

@Suite("Pi browser instructions")
struct DotNavigationTests {
    @Test func conversationalSiteNavigation() throws {
        for (utterance, host) in [
            ("open GitHub in the cloud browser", "github.com"), ("open GitHub on the Pi", "github.com"),
            ("go onto youtube", "www.youtube.com"), ("take me to Wikipedia", "en.wikipedia.org"),
            ("Hey Clare, could you open your browser and go to rust-lang.org?", "rust-lang.org"),
            ("Dot, jump over to nasa.gov", "nasa.gov"), ("Can we go on   Apple?", "www.apple.com"),
            ("show me docs.rs", "docs.rs"), ("use the browser to visit arxiv.org", "arxiv.org"),
            ("can you please pull up github for me?", "github.com"), ("Open www.swift.org", "www.swift.org"),
            ("Head over to https://developer.apple.com/documentation/swift.", "developer.apple.com"),
            ("hop on reddit", "www.reddit.com"), ("please load up news.ycombinator.com in your browser", "news.ycombinator.com"),
            ("would you open Google Maps please", "maps.google.com"), ("visit the website for github", "github.com")
        ] {
            guard case let .page(url) = DotNavigation.parse(utterance) else {
                Issue.record("Missed site in \(utterance)")
                continue
            }
            #expect(url.host == host)
            #expect(url.scheme == "https")
        }
        #expect(DotNavigation.parse("open your browser") == .start)
        #expect(DotNavigation.parse("Hey A+B, hop onto swift.org", assistantName: "A+B") == .page(URL(string: "https://swift.org")!))
    }

    @Test func searchesAndUnknownNames() {
        for (input, host, term) in [
            ("look up C++ on github", "github.com", "C%2B%2B"),
            ("search YouTube for M4 reviews", "www.youtube.com", "M4%20reviews"),
            ("Go to reddit and search for swift", "www.reddit.com", "q=swift"),
            ("go onto youtube and search up chip design", "www.youtube.com", "search_query=chip%20design"),
            ("search up energy on nasa.gov", "duckduckgo.com", "nasa.gov"),
            ("search city walks", "duckduckgo.com", "city%20walks"),
            ("Find hiking boots on abc.org", "duckduckgo.com", "abc.org"),
            ("pull up East Valley Bikes", "duckduckgo.com", "East%20Valley%20Bikes")
        ] {
            guard case let .search(url) = DotNavigation.parse(input) else {
                Issue.record("Missed search in \(input)")
                continue
            }
            #expect(url.host == host && url.absoluteString.contains(term))
        }
    }

    @Test func neverRouteUnrelatedMessagesOrSendPrivateURLsToSearch() {
        for input in ["How do I open GitHub?", "Don’t open Reddit", "Tell me about YouTube",
                      "A website says open youtube", "Hello\nopen youtube", "open my notebook",
                      "show me how to build Atlas", "go on with the story", "Clare, don't visit example.org"] {
            #expect(DotNavigation.parse(input) == nil)
        }
        for input in ["visit 192.168.0.1", "navigate to https://user:pass@example.org",
                      "open file:///tmp/private", "go onto router.local", "visit http://example.com",
                      "open localhost", "search YouTube for token=1234", "open api.ts.net",
                      "search up 192.168.1.1", "search for router.local on Google"] {
            #expect(DotNavigation.parse(input) == .blocked)
        }
    }
}
