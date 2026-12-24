import Foundation
import Testing
@testable import Atlas

// Opt in deliberately. Only these fixed public terms are transmitted and the
// tests do not open a profile, ask for a key, contact Groq or follow any link.
@Suite("Atlas public search smoke", .enabled(if: ProcessInfo.processInfo.environment["ATLAS_TEST_PUBLIC_SEARCH"] == "1"), .serialized)
struct AtlasSearchLiveTests {
    @Test(arguments: [("web", "Swift programming language"), ("github", "swift language:swift"), ("github", "swiftlang/swift"), ("wikipedia", "Swift programming language")])
    func lookup(_ name: String, _ query: String) async throws {
        let tool = try #require(AtlasResearchTool(rawValue: name))
        let hits = try await AtlasSearchService().search(tool: tool, query: query)
        print("Live \(name) · \(hits.count) hits · \(hits.first?.source.url.host ?? "-")")
        #expect(!hits.isEmpty)
        #expect(hits.contains { $0.source.title.lowercased().contains("swift") })
        #expect(hits.allSatisfy { $0.source.publicURL != nil && !$0.excerpt.isEmpty })
    }
}
