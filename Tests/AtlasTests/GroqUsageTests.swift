import Foundation
import Testing
@testable import Atlas

@MainActor
@Suite("Groq rate and usage meter", .serialized)
struct GroqUsageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readsGroqLimitsWithoutInferringDailyTokenBalance() throws {
        var snapshot = GroqUsageSnapshot(credentialID: UUID())
        let headers = [
            "x-ratelimit-limit-tokens": "8000",
            "x-ratelimit-remaining-tokens": "6791",
            "x-ratelimit-reset-tokens": "7.66s",
            "x-ratelimit-limit-requests": "1000",
            "x-ratelimit-remaining-requests": "986",
            "x-ratelimit-reset-requests": "1h2m59.56s",
            "Retry-After": "31"
        ]
        snapshot.receive(try response(200, headers: headers), now: now)
        #expect(snapshot.minuteTokens?.remaining == 6_791)
        #expect(snapshot.minuteTokens?.total == 8_000)
        #expect(snapshot.minuteTokens?.resetAt == now.addingTimeInterval(7.66))
        #expect(snapshot.dailyRequests?.remaining == 986)
        #expect(snapshot.dailyRequests?.resetAt == now.addingTimeInterval(3_779.56))
        #expect(snapshot.dailyEstimate(at: now) == nil && snapshot.retryAt == nil)
        snapshot.receive(try response(429, headers: headers), now: now)
        #expect(snapshot.retryAt == now.addingTimeInterval(31))
        snapshot.receive(try response(200, headers: [:]), now: now)
        #expect(snapshot.retryAt == nil && snapshot.minuteTokens == nil && snapshot.dailyRequests == nil)
    }

    @Test func rejectsInvalidHeadersAndUngroundedResetTimes() throws {
        #expect(GroqUsageSnapshot.duration("350ms") == 0.35)
        #expect(GroqUsageSnapshot.duration("24h") == 86_400)
        for value in ["", "-4", "2m-18s", "1.5.3s", "30seconds", "1s4", "NaN", "25h", "9999999"] {
            #expect(GroqUsageSnapshot.duration(value) == nil)
        }
        var snapshot = GroqUsageSnapshot(credentialID: UUID())
        snapshot.receive(try response(429, headers: [
            "x-ratelimit-limit-tokens": "0",
            "x-ratelimit-remaining-tokens": "4",
            "x-ratelimit-limit-requests": "1000",
            "x-ratelimit-remaining-requests": "9999",
            "Retry-After": "1month"
        ]), now: now)
        #expect(snapshot.minuteTokens == nil && snapshot.dailyRequests == nil && snapshot.retryAt == nil)
    }

    @Test func readsBothUsageLocationsWithoutCountingCacheOrDuplicateFinalReports() throws {
        var stream = GroqChatStream()
        try stream.accept(#"data: {"choices":[{"delta":{"content":"Visible"},"finish_reason":"stop"}],"x_groq":{"usage":{"total_tokens":410,"prompt_tokens":300,"prompt_tokens_details":{"cached_tokens":75}}}}"#)
        #expect(stream.countedTokens == 335)
        try stream.accept(#"data: {"choices":[],"usage":{"prompt_tokens":300,"completion_tokens":110,"prompt_tokens_details":{"cached_tokens":75}}}"#)
        try stream.accept("data: [DONE]")
        try stream.finish()
        #expect(stream.countedTokens == 335 && stream.content == "Visible")
        var plain = GroqChatStream()
        try plain.accept(#"data: {"choices":[],"usage":{"total_tokens":457}}"#)
        #expect(plain.countedTokens == 457)
    }

    @Test func badTelemetryDoesNotCorruptContentOrBecomeAnInventedCount() throws {
        var stream = GroqChatStream()
        try stream.accept(#"data: {"choices":[{"delta":{"content":"Valid"},"finish_reason":"stop"}],"usage":{"total_tokens":"bad"}}"#)
        try stream.accept(#"data: {"choices":[],"usage":{"total_tokens":3,"prompt_tokens_details":{"cached_tokens":5}}}"#)
        try stream.accept("data: [DONE]")
        try stream.finish()
        #expect(stream.countedTokens == nil && stream.content == "Valid")
    }

    @Test func localEstimateRollsOffIndividuallyAndMarksMissingCounts() throws {
        var snapshot = GroqUsageSnapshot(credentialID: UUID())
        snapshot.finish(countedTokens: nil, now: now)
        #expect(snapshot.dailyEstimate(at: now) == nil)
        snapshot.finish(countedTokens: 3_000, now: now)
        snapshot.finish(countedTokens: 5_000, now: now.addingTimeInterval(120))
        let estimate = try #require(snapshot.dailyEstimate(at: now.addingTimeInterval(200)))
        #expect(estimate.missing == 1 && estimate.remaining == 192_000)
        #expect(estimate.nextExpiry == now.addingTimeInterval(86_400))
        let nextDay = try #require(snapshot.dailyEstimate(at: now.addingTimeInterval(86_400)))
        #expect(nextDay.missing == 0 && nextDay.remaining == 195_000)
        #expect(nextDay.nextExpiry == now.addingTimeInterval(86_520))
        let renewed = try #require(snapshot.dailyEstimate(at: now.addingTimeInterval(86_520)))
        #expect(renewed.remaining == 200_000 && renewed.nextExpiry == nil)
    }

    @Test func windowsShareEncryptedTotalsButReplacedKeysCannotReceiveOldRequests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "atlas-meter-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keyStore = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: root, keyStore: keyStore)
        let first = AssistantStore(defaults: defaults, vault: vault)
        let other = AssistantStore(defaults: defaults, vault: vault)
        let key = "gsk_" + UUID().uuidString
        try await first.connectGroq(key, validate: { _ in })
        other.reloadConfiguration()
        let original = try #require(first.groqUsage)
        #expect(original === other.groqUsage)
        original.finish(countedTokens: 42)
        let reopenedVault = EncryptedVault(directory: root, keyStore: keyStore)
        let reopened = AssistantStore(defaults: defaults, vault: reopenedVault)
        #expect(reopened.groqUsage?.snapshot.dailyEstimate(at: .now)?.counted == 42)
        #expect(!String(decoding: try JSONEncoder().encode(original.snapshot), as: UTF8.self).contains(key))
        try await first.connectGroq("gsk_" + UUID().uuidString, validate: { _ in })
        let fresh = try #require(first.groqUsage)
        #expect(fresh !== original)
        #expect(fresh.snapshot.dailyEstimate(at: .now) == nil)
        fresh.finish(countedTokens: 111)
        original.finish(countedTokens: 999)
        other.reloadConfiguration()
        #expect(other.groqUsage?.snapshot.dailyEstimate(at: .now)?.counted == 111)
        try first.disconnectGroq()
        #expect(first.groqUsage == nil)
        #expect(try vault.read(GroqUsageSnapshot.self, key: "assistant-groq-usage-v1") == nil)
    }

    private func response(_ code: Int, headers: [String: String]) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: URL(string: "https://fixture.invalid/")!,
                                    statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers))
    }
}
