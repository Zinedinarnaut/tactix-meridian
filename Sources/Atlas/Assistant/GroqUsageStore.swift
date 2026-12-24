#if os(macOS)
import Foundation
import Observation

/// Groq's token headers are per minute. Its request headers are per day.
/// Neither is a daily token balance. Keep the local estimate separate.
struct GroqUsageSnapshot: Codable {
    static let freeDailyTokens = 200_000
    static let window: TimeInterval = 86_400
    let credentialID: UUID
    let model: String
    private(set) var reportedAt: Date?
    private(set) var minuteTokens: Limit?
    private(set) var dailyRequests: Limit?
    private(set) var retryAt: Date?
    private var samples: [Sample] = []
    private var hasMeasuredUsage = false

    struct Limit: Codable, Equatable {
        let remaining: Int
        let total: Int
        let resetAt: Date?

        init?(_ response: HTTPURLResponse, unit: String, now: Date) {
            func header(_ field: String) -> String? {
                response.value(forHTTPHeaderField: "x-ratelimit-\(field)-\(unit)")
            }
            guard let total = header("limit").flatMap(Int.init), (1...1_000_000_000).contains(total),
                  let remaining = header("remaining").flatMap(Int.init), (0...total).contains(remaining)
            else { return nil }
            self.remaining = remaining
            self.total = total
            resetAt = header("reset").flatMap(GroqUsageSnapshot.duration).map { now.addingTimeInterval($0) }
        }
    }

    private struct Sample: Codable {
        let at: Date
        let tokens: Int?
    }

    struct Estimate {
        let counted: Int
        let missing: Int
        let nextExpiry: Date?
        var remaining: Int { max(0, GroqUsageSnapshot.freeDailyTokens - counted) }
    }

    init(credentialID: UUID, model: String = GroqAssistantClient.model) {
        self.credentialID = credentialID
        self.model = model
    }

    mutating func receive(_ http: HTTPURLResponse, now: Date) {
        guard http.statusCode == 200 || http.statusCode == 429 else { return }
        reportedAt = now
        minuteTokens = Limit(http, unit: "tokens", now: now)
        dailyRequests = Limit(http, unit: "requests", now: now)
        retryAt = http.statusCode == 429
            ? http.value(forHTTPHeaderField: "Retry-After").flatMap(Self.duration).map { now.addingTimeInterval($0) }
            : nil
        prune(now: now)
    }

    mutating func finish(countedTokens: Int?, now: Date) {
        prune(now: now)
        if countedTokens != nil { hasMeasuredUsage = true }
        samples.append(Sample(at: now, tokens: countedTokens))
    }

    mutating func prune(now: Date) {
        samples.removeAll { now.timeIntervalSince($0.at) >= Self.window }
        if let reportedAt, now.timeIntervalSince(reportedAt) >= Self.window {
            self.reportedAt = nil
            minuteTokens = nil
            dailyRequests = nil
            retryAt = nil
        }
    }

    func dailyEstimate(at now: Date) -> Estimate? {
        var counted = 0, known = 0, missing = 0
        var nextExpiry: Date?
        for sample in samples where now.timeIntervalSince(sample.at) < Self.window {
            guard let tokens = sample.tokens else { missing += 1; continue }
            known += 1
            counted += tokens
            if tokens > 0 {
                let expiry = sample.at.addingTimeInterval(Self.window)
                nextExpiry = min(nextExpiry ?? expiry, expiry)
            }
        }
        // A fresh install has no data, which doesn't imply a full allowance.
        guard known > 0 || (hasMeasuredUsage && missing == 0) else { return nil }
        return Estimate(counted: counted, missing: missing, nextExpiry: nextExpiry)
    }

    /// Groq returns durations such as "2m59.56s" and "7.66s". Retry-After
    /// is in seconds. Ignore malformed fields rather than guessing a reset.
    static func duration(_ raw: String) -> TimeInterval? {
        guard raw.utf8.count <= 64 else { return nil }
        var tail = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard !tail.isEmpty else { return nil }
        var seconds = 0.0
        var first = true
        while !tail.isEmpty {
            let digits = tail.prefix { $0.isNumber || $0 == "." }
            guard let number = Double(digits), number.isFinite else { return nil }
            tail.removeFirst(digits.count)
            if tail.hasPrefix("ms") { seconds += number / 1_000; tail.removeFirst(2) }
            else if let unit = tail.popFirst() {
                switch unit {
                case "h": seconds += number * 3_600
                case "m": seconds += number * 60
                case "s": seconds += number
                default: return nil
                }
            } else if first { seconds += number }
            else { return nil }
            first = false
        }
        return (0...window).contains(seconds) ? seconds : nil
    }
}

/// Windows for one profile share a ledger. Persist only counts, dates, and
/// the random local credential ID, never a key, prompt or response body.
@MainActor @Observable
final class GroqUsageStore {
    private static let record = "assistant-groq-usage-v1"
    private static let stores = NSMapTable<EncryptedVault, GroqUsageStore>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory)
    private let vault: EncryptedVault
    private(set) var snapshot: GroqUsageSnapshot

    static func connect(credentialID: UUID?, vault: EncryptedVault) -> GroqUsageStore? {
        guard let credentialID else {
            stores.removeObject(forKey: vault)
            try? vault.remove(key: record)
            return nil
        }
        if let existing = stores.object(forKey: vault), existing.snapshot.credentialID == credentialID {
            return existing
        }
        let store = GroqUsageStore(credentialID: credentialID, vault: vault)
        stores.setObject(store, forKey: vault)
        return store
    }

    private init(credentialID: UUID, vault: EncryptedVault) {
        self.vault = vault
        if var stored = try? vault.read(GroqUsageSnapshot.self, key: Self.record),
           stored.credentialID == credentialID, stored.model == GroqAssistantClient.model {
            stored.prune(now: Date())
            snapshot = stored
        } else {
            snapshot = GroqUsageSnapshot(credentialID: credentialID)
        }
    }

    func receive(_ http: HTTPURLResponse) {
        guard Self.stores.object(forKey: vault) === self else { return }
        snapshot.receive(http, now: Date())
        if http.statusCode == 429 { save() }
    }

    func finish(countedTokens: Int?) {
        guard Self.stores.object(forKey: vault) === self else { return }
        snapshot.finish(countedTokens: countedTokens, now: Date())
        save()
    }

    private func save() {
        guard vault.state == .ready else { return }
        try? vault.write(snapshot, key: Self.record)
    }
}
#endif
