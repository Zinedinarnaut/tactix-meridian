import Foundation
import Testing
@testable import Atlas

@Suite("Dot automatic public search")
struct DotWebSearchTests {
    @Test func explicitCommandsOnlySendTheRequestedTerms() throws {
        for prompt in ["Search the web for Swift programming language.",
                       "Please look up Swift programming language!",
                       "Can you research Swift programming language?",
                       "web search Swift programming language",
                       "Hey Dot, search online for Swift programming language"] {
            let plan = try #require(DotWebSearch.lookup(prompt))
            #expect(plan == ResearchOptions(tool: .web, keywords: "Swift programming language"))
            #expect(DotWebSearch.permits(plan, for: prompt))
        }
    }

    @Test func freshQuestionsTriggerPublicLookups() throws {
        for prompt in ["What is the weather in Sydney today?", "Who won the match yesterday?",
                       "Latest Swift release date", "Who is the CEO of Apple?",
                       "What is the current exchange rate for AUD?"] {
            #expect(DotWebSearch.timeSensitive(prompt))
            let plan = try #require(DotWebSearch.lookup(prompt))
            #expect(plan.tool == .web)
            #expect(!plan.swarm)
            #expect(DotWebSearch.permits(plan, for: prompt))
        }
    }

    @Test func keepPrivateInputsOutOfAutomaticLookups() {
        for prompt in ["Search my tabs for Swift", "Search for someone@example.org",
                       "Search for /Users/example/Documents/notes", "Search for 192.168.42.20",
                       "Search for host.internal", "Latest price in this attachment",
                       "Search for account details", "Search for the number 1234 5678 9012",
                       "Search for token=example", "Search the web for \(String(repeating: "x", count: 270))",
                       "Search for Swift\nlanguage", "Search for Swift\u{200B}language",
                       "Search the clipboard for Swift", "Search this page for Swift"] {
            #expect(!DotWebSearch.eligible(prompt))
            #expect(DotWebSearch.lookup(prompt) == nil)
            #expect(!DotWebSearch.permits(.init(tool: .web, keywords: "Swift"), for: prompt))
        }
    }

    @Test func unrelatedTasksAndOptOutsDoNotTriggerSearch() {
        for prompt in ["What is the Swift programming language?", "Hello",
                       "Write a weather report for today", "Remind me to check the weather tonight",
                       "Do not search the web for recent news", "Latest Swift news without browsing",
                       "Don’t search for today’s forecast", "Summarize the latest news offline",
                       "/search latest Swift", "Search for Swift on GitHub", "Search Wikipedia for Swift",
                       "Search for Swift on YouTube", "Search for Swift in the browser"] {
            #expect(DotWebSearch.lookup(prompt) == nil)
        }
    }

    @Test func followUpRequiresAPublicAntecedent() throws {
        let prompt = "Could you search for it please?"
        #expect(DotWebSearch.followUp(prompt))
        #expect(DotWebSearch.lookup(prompt) == nil)
        #expect(DotWebSearch.lookup(prompt, previous: "search for it") == nil)
        #expect(DotWebSearch.lookup(prompt, previous: "Check my notebook") == nil)
        let plan = try #require(DotWebSearch.lookup(prompt, previous: "Swift programming language"))
        #expect(plan == ResearchOptions(tool: .web, keywords: "Swift programming language"))
        #expect(!DotWebSearch.followUp("Search for Swift programming language"))
    }

    @Test func modelCanNarrowTermsButCannotAddPrivateOrUnrelatedTerms() {
        let prompt = "Compare the latest Swift and Rust releases"
        let narrowed = ResearchOptions(tool: .web, keywords: "SWIFT Rust releases")
        #expect(DotWebSearch.permits(narrowed, for: prompt))
        for plan in [ResearchOptions(tool: .web, keywords: "Swift MacBook"),
                     .init(tool: .web, keywords: "Swift my address"),
                     .init(tool: .web, keywords: "Swift", swarm: true),
                     .init(tool: .web, keywords: "!!!"),
                     .init(tool: .web, keywords: ""),
                     .init(tool: .calculator, keywords: "Swift"),
                     .init(tool: .none, keywords: "Swift")] {
            #expect(!DotWebSearch.permits(plan, for: prompt))
        }
    }

    // One fixed, public query only. No profile, model credentials or site visits.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_SEARCH_PROBE"] == "1"))
    func liveSwiftSearch() async throws {
        let hits = try await AtlasSearchService().search(tool: .web, query: "Swift programming language")
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.source.publicURL != nil })
        #expect(hits.contains { $0.source.title.localizedCaseInsensitiveContains("Swift") })
    }
}
