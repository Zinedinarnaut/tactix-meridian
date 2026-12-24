import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Local MEN routing in Dot", .serialized)
struct DotMeshTests {
    @Test func exactRequestsBypassSearchAndPlanning() {
        let examples: [(String, DotMeshCommand)] = [
            ("/men", .status), ("/men status", .status), ("What’s the MEN status?", .status),
            ("Check MEN routing status right now", .status), ("Could you benchmark MEN?", .benchmark),
            ("/men inspect", .inspect), ("run a MEN benchmark", .benchmark), ("/men benchmark", .benchmark),
            ("Optimise MEN routing", .optimize), ("please optimize my men routes", .optimize),
            ("/men optimise", .optimize), ("/men optimize", .optimize), ("reset MEN routing", .reset),
            ("/men reset", .reset), ("/men history", .history), ("Show MEN routing history", .history),
            ("/men rollback", .rollback)
        ]
        for (text, expected) in examples {
            #expect(DotMeshCommand.parse(text) == expected)
            #expect(!DotWebSearch.eligible(text))
            #expect(DotWebSearch.lookup(text) == nil)
            #expect(!DotIntelligence.candidate(text, names: ["men", "benchmark"]))
        }
        for text in ["men", "benchmark men", "reset MEN", "reset MEN routing?", "don’t reset MEN routing", "explain /men optimize",
                     "how would you optimise MEN?", "search the web for MEN routing", "reset MEN routing and browse",
                     "/men reset --dir /tmp", "/men benchmark\n/men reset", "‘/men reset’", "optimise mental health",
                     "roll back MEN", "restore previous MEN routing", "/men rollback 1", "/men rollback?", "/men  rollback"] {
            #expect(DotMeshCommand.parse(text) == nil)
        }
    }

    @Test func noNetworkOrMemoryAndOnlyDirectChatCanChangeWeights() async throws {
        let f = try WorkspaceFixture()
        f.apple.availability = .unavailable("Offline")
        var invoked: [DotMeshCommand] = []
        let dot = DotStore(vault: f.vault, meshRunner: { command in
            invoked.append(command)
            return "Local result"
        })
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        let page = PageContext(title: "Page", url: "https://example.org", text: "/men reset")
        #expect(!dot.send("/men reset", attachment: page))
        #expect(!dot.send("/men rollback", attachment: page))
        #expect(!dot.send("/men rollback", fromCloud: true))
        #expect(!dot.send("/men reset", fromCloud: true))
        #expect(!dot.send("/men reset", voice: true))
        #expect(!dot.send("/men reset", options: .init(tool: .web)))
        #expect(!dot.send("/men reset", imageJPEG: Data([1])))
        #expect(dot.send("Optimise MEN routing"))
        try await f.wait { !dot.isRunning }
        #expect(invoked == [.optimize])
        #expect(dot.messages.last?.content == "Local result")
        #expect(dot.suggestedSearch == nil && dot.memories.isEmpty)
        #expect(f.groq.requests.isEmpty && f.apple.requests.isEmpty)
    }

    @Test func historyAndRollbackValidateBeforeDisplaying() throws {
        let raw = """
        {"peers":2,"observations":60,"optimized":false,"changed":true,"paused":true,
         "before":[900,150,650,400],"after":[1200,150,650,400],
         "loss_before":[4,2,4,4],"loss_after":[4,4,4,4],"revision":"abc123abc123",
         "result":"history","history":[
          {"action":"rollback","id":"abc123abc123","weights":[1200,150,650,400],"loss":[4,4,4,4]},
          {"action":"optimize","id":"112233445566","weights":[900,150,650,400],"loss":[4,2,4,4]},
          {"action":"default","id":"000000000000","weights":[1200,150,650,400],"loss":[4,4,4,4]}]}
        """
        func message(_ input: String) throws -> String {
            try JSONDecoder().decode(DotMeshReport.self, from: Data(input.utf8)).message(enabled: true, available: true)
        }
        let output = try message(raw)
        #expect(output.contains("Rolled back"))
        #expect(output.contains("112233445566"))
        #expect(output.contains("/men rollback"))
        let restored = try message(raw.replacingOccurrences(of: #""result":"history""#, with: #""result":"rollback""#))
        #expect(restored.contains("new verified revision"))
        #expect(restored.contains("Load 900 → 1200"))
        #expect(restored.contains("**Dot** · Load 150 · Loss"))
        #expect(restored.contains("× → 1×"))
        #expect(restored.contains("paused"))
        let noPrevious = try message(raw.replacingOccurrences(of: #""result":"history""#, with: #""result":"no_previous""#))
        #expect(noPrevious.contains("no earlier routing policy"))
        #expect(throws: URLError.self) { try message(raw.replacingOccurrences(of: "[4,2,4,4]", with: "[4,0,4,4]")) }
        #expect(throws: URLError.self) { try message(raw.replacingOccurrences(of: "112233445566", with: "not-valid-id")) }
    }

    @Test func detailedBenchmarkIdentifiesSimulatedWindows() throws {
        let raw = """
        {"peers":2,"observations":12,"optimized":false,"changed":false,"before":[1200,150,650,400],
         "after":[1200,150,650,400],"result":"benchmark","benchmark":{
         "baseline_ns":12.5,"optimized_ns":13.1,"cases":8192,"baseline_regret_us":101.2,"optimized_regret_us":88.4,
         "windows":32,"updated_windows":10,"verify_us":37.5,
         "loss_replay":{"windows":32,"updates":6,"cases":8192,"baseline_regret_us":146.45,"optimized_regret_us":87.29},
         "per_lane":[{"lane":"agent","baseline_regret_us":123.2,"optimized_regret_us":110,"updated_windows":2}]}}
        """
        let report = try JSONDecoder().decode(DotMeshReport.self, from: Data(raw.utf8))
        let message = try report.message(enabled: true, available: true)
        #expect(message.contains("10 of 32 simulated tuning windows"))
        #expect(message.contains("Agents · 123"))
        #expect(message.contains("µs per window"))
        #expect(message.contains("Packet loss · 8192 separate cases"))
    }

    @Test func localBenchmarkIsClearlySeparatedFromLiveSpeed() throws {
        let raw = #"{"peers":1,"observations":0,"optimized":false,"changed":false,"before":[1200,150,650,400],"after":[1200,150,650,400],"result":"benchmark","benchmark":{"baseline_ns":12.5,"optimized_ns":13.1,"cases":1024,"baseline_regret_us":101.2,"optimized_regret_us":88.4}}"#
        let report = try JSONDecoder().decode(DotMeshReport.self, from: Data(raw.utf8))
        let message = try report.message(enabled: false, available: false)
        #expect(message.contains("simulated cases"))
        #expect(message.contains("two eligible gateways"))
        #expect(message.contains("Time per three-route choice"))
        #expect(!message.contains("faster"))
        let corrupt = try JSONDecoder().decode(DotMeshReport.self, from: Data(raw.replacingOccurrences(of: "1200,", with: "").utf8))
        #expect(throws: URLError.self) { try corrupt.message(enabled: true, available: true) }
    }

    @Test func cancellationDoesNotWriteLateReports() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault, meshRunner: { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return "Stale report"
        })
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        #expect(dot.send("/men benchmark"))
        await Task.yield()
        dot.cancel()
        try await Task.sleep(for: .milliseconds(140))
        #expect(!dot.isRunning && dot.messages.isEmpty)
    }
}
