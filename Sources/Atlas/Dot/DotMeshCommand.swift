import Foundation

/// Only a complete user request can select one of the local operations.
/// No model answers, command arguments or page text reach the helper.
enum DotMeshCommand: String, Sendable {
    case status, benchmark, optimize, reset, history, rollback, inspect

    static func parse(_ prompt: String) -> Self? {
        let raw = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 180, !raw.contains(where: \.isNewline) else { return nil }
        let text = raw.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.hasPrefix("/") {
            switch text {
            case "/men", "/men status": return .status
            case "/men benchmark": return .benchmark
            case "/men optimise", "/men optimize": return .optimize
            case "/men reset": return .reset
            case "/men history": return .history
            case "/men inspect": return .inspect
            case "/men rollback" where raw == "/men rollback": return .rollback
            default: return nil
            }
        }
        guard text.contains("men") || text.contains("mesh encrypted network") else { return nil }
        let request = text.replacingOccurrences(
            of: #"^(?:dot,? )?(?:(?:can|could|would) you )?(?:please )?"#,
            with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            .replacingOccurrences(of: #" (?:please|for me|right now|now)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "mesh encrypted network", with: "men")
        if request.range(of: #"^(?:(?:show|check|what is|what's) (?:the |my )?)?(?:men (?:routing )?status|status of men|status of men routing)$"#,
                         options: .regularExpression) != nil { return .status }
        // A bare lowercase "men" could be an ordinary word.
        guard raw.contains("MEN") || text.contains("mesh encrypted network") ||
                text.contains("men routing") || text.contains("men routes") else { return nil }
        if request.range(of: #"^(?:(?:show|list|check) (?:the |my )?)?men (?:routing )?(?:history|revisions)$"#,
                         options: .regularExpression) != nil { return .history }
        if request.range(of: #"^(?:benchmark (?:my |the )?men(?: routing| routes)?|run (?:a |the )?men (?:routing )?benchmark)$"#,
                         options: .regularExpression) != nil { return .benchmark }
        guard !text.contains("?") || text.range(of: #"^(?:dot,? )?(?:can|could|would) you "#, options: .regularExpression) != nil else { return nil }
        if request.range(of: #"^(?:optimi[sz]e|tune) (?:my |the )?men(?: routing| routes)?$"#,
                         options: .regularExpression) != nil { return .optimize }
        if ["reset men routing", "reset men routes", "reset men routing weights", "reset men weights"].contains(request) {
            return .reset
        }
        return nil
    }

    var progress: String {
        switch self {
        case .status: "Checking MEN…"
        case .benchmark: "Replaying routing scenarios…"
        case .optimize: "Checking route performance…"
        case .reset: "Restoring routing defaults…"
        case .history: "Checking routing history…"
        case .inspect: "Verifying routing programs…"
        case .rollback: "Verifying the previous routing policy…"
        }
    }

    /// This launcher uses only the signed bundle location verified at install.
    /// Keep both process startup and reading the bounded report off the UI actor.
    static func run(_ command: Self) async throws -> String {
        let mesh = AtlasMesh.current
        guard mesh.paired else { return "Pair a gateway with this Mac before using MEN." }
        let report = try await AtlasMesh.dotReport(command)
        return try report.message(enabled: mesh.enabled, available: mesh.available)
    }
}

struct DotMeshReport: Decodable, Sendable {
    enum Lane: String, Decodable, CaseIterable, Sendable {
        case browser, dot, agent, services
        var label: String { self == .agent ? "Agents" : rawValue.capitalized }
    }

    struct Benchmark: Decodable, Sendable {
        struct Row: Decodable, Sendable {
            let lane: Lane
            let baseline_regret_us, optimized_regret_us: Double
            let updated_windows: Int
        }
        let baseline_ns, optimized_ns, baseline_regret_us, optimized_regret_us: Double
        let cases: Int
        let updated_windows, windows: Int?
        let verify_us: Double?
        let per_lane: [Row]?
        struct LossReplay: Decodable, Sendable {
            let cases, windows, updates: Int
            let baseline_regret_us, optimized_regret_us: Double
        }
        let loss_replay: LossReplay?

        func message() throws -> String {
            guard cases > 0, [baseline_ns, optimized_ns, baseline_regret_us, optimized_regret_us]
                .allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw URLError(.cannotParseResponse) }
            func number(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(2))) }
            var text = """
            **MEN benchmark · \(cases) simulated cases**

            Default → candidate
            - Time per three-route choice · \(number(baseline_ns)) → \(number(optimized_ns)) ns
            - Mean delay above the best route · \(number(baseline_regret_us)) → \(number(optimized_regret_us)) µs
            """
            if let rows = per_lane, !rows.isEmpty {
                guard rows.count <= 4, Set(rows.map(\.lane)).count == rows.count else { throw URLError(.cannotParseResponse) }
                text += "\n\n**Excess delay by lane**"
                for row in rows {
                    guard row.updated_windows >= 0, [row.baseline_regret_us, row.optimized_regret_us]
                        .allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw URLError(.cannotParseResponse) }
                    text += "\n- \(row.lane.label) · \(number(row.baseline_regret_us)) → \(number(row.optimized_regret_us)) µs"
                }
            }
            if let updated_windows, let windows {
                guard windows > 0, (0...windows).contains(updated_windows) else { throw URLError(.cannotParseResponse) }
                text += "\n\nUpdated \(updated_windows) of \(windows) simulated tuning windows."
            }
            if let verify_us {
                guard verify_us.isFinite, verify_us >= 0 else { throw URLError(.cannotParseResponse) }
                text += "\nTuning and verification averaged \(number(verify_us)) µs per window."
            }
            if let loss = loss_replay {
                guard loss.cases > 0, loss.windows > 0, (0...loss.windows).contains(loss.updates),
                      [loss.baseline_regret_us, loss.optimized_regret_us].allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                    throw URLError(.cannotParseResponse)
                }
                text += "\n\n**Packet loss · \(loss.cases) separate cases**"
                text += "\nAt equal load, mean excess delay changed from \(number(loss.baseline_regret_us)) to \(number(loss.optimized_regret_us)) µs."
            }
            return text + "\n\nLower is better. This local replay didn’t measure browsing speed or change routing."
        }
    }

    struct Revision: Decodable, Sendable {
        enum Action: String, Decodable, Sendable {
            case `default`, optimize, reset, rollback, legacy
            var label: String {
                switch self {
                case .default: "Original defaults"
                case .optimize: "Tuned"
                case .reset: "Reset"
                case .rollback: "Rolled back"
                case .legacy: "Earlier format"
                }
            }
        }
        let id: String
        let action: Action
        let weights, loss: [Int]
    }

    enum Result: String, Decodable, Sendable {
        case singlePeer = "single_peer"
        case noPrevious = "no_previous"
        case collecting, unchanged, applied, reset, benchmark, status, offline, history, rollback, inspect
    }
    let result: Result
    let peers, observations: Int
    let optimized, changed: Bool
    let paused: Bool?
    let last: String?
    let pending: Int?
    let before, after: [Int]
    let loss_before, loss_after: [Int]?
    let revision: String?
    let history: [Revision]?
    let can_rollback: Bool?
    let programs: [String]?
    let benchmark: Benchmark?

    private func valid(_ weights: [Int], _ loss: [Int]?) -> Bool {
        guard weights.count == Lane.allCases.count, weights.allSatisfy({ (1...6000).contains($0) }) else { return false }
        guard let loss else { return true }
        return loss.count == weights.count && loss.allSatisfy { (2...8).contains($0) }
    }

    private func validID(_ id: String) -> Bool {
        id.utf8.count == 12 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func multiplier(_ quarters: Int) -> String {
        (Double(quarters) / 4).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private func historyMessage() throws -> String {
        guard let history, (1...8).contains(history.count) else { throw URLError(.cannotParseResponse) }
        var text = "**MEN routing history**\n\nNewest first. Each pair shows load / loss in browser, Dot, agents and services order."
        for item in history {
            guard validID(item.id), valid(item.weights, item.loss) else { throw URLError(.cannotParseResponse) }
            let values = zip(item.weights, item.loss).map { "\($0)/\(multiplier($1))" }.joined(separator: " · ")
            text += "\n\n**\(item.action.label)** · `\(item.id)`\n\(values)"
        }
        if can_rollback ?? (history.count > 1) { text += "\n\nType `/men rollback` to restore the previous policy." }
        return text
    }

    private var weights: String {
        Lane.allCases.enumerated().map { i, lane in
            func value(_ old: String, _ new: String) -> String { old == new ? new : "\(old) → \(new)" }
            let load = value(String(before[i]), String(after[i]))
            var values = "Load \(load)"
            if let current = loss_after?[i] {
                values += " · Loss " + value(multiplier(loss_before?[i] ?? current), multiplier(current))
            }
            let updated = before[i] != after[i] || (loss_before != nil && loss_before?[i] != loss_after?[i])
            let name = updated ? "**\(lane.label)**" : lane.label
            return "- \(name) · \(values)"
        }.joined(separator: "\n")
    }

    func message(enabled: Bool, available: Bool) throws -> String {
        guard (0...8).contains(peers), observations >= 0,
              valid(before, loss_before), valid(after, loss_after),
              revision.map(validID) ?? true else { throw URLError(.cannotParseResponse) }
        let state = !enabled ? "Off" : (available ? "Enabled" : "Helper unavailable")
        let summary = "**MEN · \(state)**\n\n\(peers) paired gateway\(peers == 1 ? "" : "s") · \(observations) observations"
        let single = "Routing needs two eligible gateways to compare live paths."
        let note: String
        switch result {
        case .history: return try historyMessage()
        case .inspect:
            guard let programs, programs.count == Lane.allCases.count,
                  programs.allSatisfy({ $0.utf8.count <= 768 && $0.split(separator: "\n").count == 7 && !$0.contains("`") }) else {
                throw URLError(.cannotParseResponse)
            }
            var text = "**Zero · ARM64**\n\nEach lane scores round-trip time, active streams and packet loss. Lower scores win. The first and third instructions set the load weight and loss multiplier in quarters."
            for (lane, code) in zip(Lane.allCases, programs) {
                text += "\n\n**\(lane.label)**\n\n```asm\n\(code)\n```"
            }
            return text
        case .benchmark:
            guard let benchmark else { throw URLError(.cannotParseResponse) }
            return try benchmark.message() + (peers < 2 ? " " + single : "")
        case .singlePeer: note = single
        case .collecting: note = "I need at least 45 comparisons on one lane to tune it. The busiest lane has \(pending ?? 0) in this round."
        case .unchanged: note = "I kept the current weights. No candidate passed the improvement checks."
        case .applied: note = "I applied the verified weights for new connections."
        case .reset: note = "I restored the default weights."
        case .rollback: note = "I restored the previous policy as a new verified revision."
        case .noPrevious: note = "There’s no earlier routing policy to restore. The current policy is unchanged."
        case .offline: note = "Start MEN in Settings → Browsing and restart TACTIX Meridian to collect live measurements."
        case .status:
            if peers < 2 { note = single }
            else if !enabled || !available { note = "Live measurements start when MEN is running." }
            else if last == "failed" { note = "I couldn’t verify the last change. I kept the previous settings." }
            else {
                let policy = optimized ? "Verified weights are in use." : "Default weights are selected."
                note = paused == true ? policy : policy + " The next automatic check runs at 60 comparisons per lane. The furthest along has \(pending ?? 0)."
            }
        }
        let tuning = paused == true ? " Automatic tuning is paused for this session. Use `/men optimise` to resume." : ""
        let id = revision.map { " · `\($0)`" } ?? ""
        return "\(summary)\n\n\(note)\(tuning)\n\n**Routing weights**\(id)\n\(weights)"
    }
}
