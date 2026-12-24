import Foundation
import Observation

/// Values are authenticated round trips, separate from the process-wide
/// routing switch. A null measurement is a failed check, never zero latency.
struct MeshStatusReport: Decodable, Sendable {
    let pi: Double?
    let lanes: [AtlasMesh.Lane: Double]
    let hasServiceReport: Bool
    let redis: Double?
    let database: Double?

    enum CodingKeys: String, CodingKey {
        case pi = "pi_ms", lanes = "lanes_ms", hasServiceReport = "status_available"
        case redis = "redis_ms", database = "db_ms"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pi = try values.decode(Double?.self, forKey: .pi)
        hasServiceReport = try values.decode(Bool.self, forKey: .hasServiceReport)
        redis = try values.decode(Double?.self, forKey: .redis)
        database = try values.decode(Double?.self, forKey: .database)
        let raw = try values.decode([String: Double?].self, forKey: .lanes)
        guard Set(raw.keys) == Set(AtlasMesh.Lane.allCases.map(\.rawValue)),
              hasServiceReport ? pi != nil : (redis == nil && database == nil),
              (Array(raw.values) + [pi, redis, database]).compactMap({ $0 }).allSatisfy({ (0...5000).contains($0) })
        else { throw URLError(.cannotParseResponse) }
        lanes = Dictionary(uniqueKeysWithValues: raw.compactMap { key, time in
            guard let lane = AtlasMesh.Lane(rawValue: key), let time else { return nil }
            return (lane, time)
        })
    }

    enum Link { case reached, unanswered, unknown }

    /// An exit reply proves forwarding worked even if the independent
    /// services check failed. A missing first hop leaves the exit unknown.
    func link(_ lane: AtlasMesh.Lane, toExit: Bool) -> Link {
        if lanes[lane] != nil { return .reached }
        if toExit { return pi == nil ? .unknown : .unanswered }
        return pi == nil ? .unanswered : .reached
    }

    var median: Double? {
        let times = lanes.values.sorted()
        guard !times.isEmpty else { return nil }
        return (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
    }
}

enum MeshRoutingState: Equatable {
    case off, unavailable, checking, healthy, partial, unreachable

    init(enabled: Bool, available: Bool, replies: Int?) {
        if !enabled { self = .off }
        else if !available { self = .unavailable }
        else if let replies {
            if replies == 0 { self = .unreachable }
            else { self = replies == AtlasMesh.Lane.allCases.count ? .healthy : .partial }
        } else { self = .checking }
    }
}

/// All windows share one sample and a minimum interval. Each probe temporarily
/// uses one slot per lane on the relay, so repeated tab switches must coalesce.
@MainActor @Observable
final class MeshStatusMonitor {
    static let shared = MeshStatusMonitor()
    private(set) var report: MeshStatusReport?
    private(set) var checked: Date?
    private(set) var checking = false
    private(set) var nextCheck = ContinuousClock.now
    @ObservationIgnored private let probe: @Sendable () async throws -> MeshStatusReport

    init(probe: @escaping @Sendable () async throws -> MeshStatusReport = { try await AtlasMesh.probe() }) {
        self.probe = probe
    }

    func refresh() async {
        guard !Task.isCancelled, !checking, ContinuousClock.now >= nextCheck else { return }
        checking = true
        nextCheck = .now + .seconds(10)
        defer { checking = false }
        // The shared sample can finish for another visible window if the
        // initiating view disappears. Its process has a five-second deadline.
        let sample = Task { [probe] in try await probe() }
        do { report = try await sample.value }
        catch is CancellationError { return }
        catch { report = nil }
        checked = Date()
    }
}
