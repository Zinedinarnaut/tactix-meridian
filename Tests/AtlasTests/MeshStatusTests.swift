import Foundation
import Testing
@testable import Atlas

struct MeshStatusTests {
    private static let sample = #"{"pi_ms":1.7,"lanes_ms":{"browser":16,"agent":7,"dot":10,"services":12},"status_available":true,"redis_ms":0.21,"db_ms":null}"#

    private static func read(_ json: String) throws -> MeshStatusReport {
        try JSONDecoder().decode(MeshStatusReport.self, from: Data(json.utf8))
    }

    @Test func independentMeasurements() throws {
        let value = try Self.read(Self.sample)
        #expect(value.lanes.count == 4)
        #expect(value.median == 11)
        #expect(value.redis == 0.21)
        #expect(value.database == nil)
        let reduced = try Self.read(Self.sample.replacingOccurrences(of: "16", with: "null"))
        #expect(reduced.lanes[.browser] == nil)
        #expect(reduced.median == 10)
        #expect(MeshRoutingState(enabled: true, available: true, replies: reduced.lanes.count) == .partial)
    }

    @Test func probeNeverMeansRoutingWasEnabled() {
        #expect(MeshRoutingState(enabled: false, available: false, replies: 4) == .off)
        #expect(MeshRoutingState(enabled: true, available: false, replies: 4) == .unavailable)
        #expect(MeshRoutingState(enabled: true, available: true, replies: 4) == .healthy)
        #expect(MeshRoutingState(enabled: true, available: true, replies: 0) == .unreachable)
    }

    @Test func noReadingsWithoutAReply() throws {
        let missing = try Self.read(#"{"pi_ms":null,"lanes_ms":{"browser":null,"agent":null,"dot":null,"services":null},"status_available":false,"redis_ms":null,"db_ms":null}"#)
        #expect(!missing.hasServiceReport && missing.median == nil && missing.pi == nil)
        for invalid in ["-1", "7000", "true", #""10""#] {
            #expect(throws: (any Error).self) { try Self.read(Self.sample.replacingOccurrences(of: "1.7", with: invalid)) }
        }
        for (key, replacement) in [("true", "false"), ("dot", "other"), ("1.7", "null")] {
            #expect(throws: (any Error).self) { try Self.read(Self.sample.replacingOccurrences(of: key, with: replacement)) }
        }
    }

    @MainActor @Test func coalescesRapidRefreshes() async throws {
        let monitor = MeshStatusMonitor { try Self.read(Self.sample) }
        await monitor.refresh()
        let date = try #require(monitor.checked)
        await monitor.refresh()
        #expect(monitor.checked == date)
        #expect(!monitor.checking && monitor.report?.median == 11)
    }

    @Test func diagramOnlyMarksConfirmedHops() throws {
        let reduced = try Self.read(Self.sample.replacingOccurrences(of: "16", with: "null"))
        #expect(reduced.link(.dot, toExit: true) == .reached)
        #expect(reduced.link(.browser, toExit: false) == .reached)
        #expect(reduced.link(.browser, toExit: true) == .unanswered)
        let isolated = try Self.read(#"{"pi_ms":null,"lanes_ms":{"browser":null,"agent":null,"dot":null,"services":10},"status_available":false,"redis_ms":null,"db_ms":null}"#)
        #expect(isolated.link(.browser, toExit: false) == .unanswered)
        #expect(isolated.link(.browser, toExit: true) == .unknown)
        #expect(isolated.link(.services, toExit: false) == .reached)
        #expect(isolated.link(.services, toExit: true) == .reached)
    }

    @MainActor @Test func cancellingViewDoesNotPublishFailedCheck() async {
        let monitor = MeshStatusMonitor { throw CancellationError() }
        await monitor.refresh()
        #expect(!monitor.checking && monitor.checked == nil)

        let shared = MeshStatusMonitor {
            try await Task.sleep(for: .milliseconds(30))
            return try Self.read(Self.sample)
        }
        let first = Task { await shared.refresh() }
        while !shared.checking && shared.checked == nil { await Task.yield() }
        first.cancel()
        await first.value
        #expect(shared.report?.median == 11)
    }
}
