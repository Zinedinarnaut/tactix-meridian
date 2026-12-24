import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot Pi task isolation", .serialized)
struct DotCloudTests {
    @Test func boundedPayloadsAndStableRequestID() throws {
        var plan = DotCloudPlan()
        plan.prompt = "Water plants"
        plan.keywords = "old research keywords"
        plan.summarize = true
        let payload = try #require(try DotCloudCommand.create(plan).payload())
        let object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Set(object.keys) == ["id", "kind", "prompt", "keywords", "nextRun", "cadence"])
        #expect(object["keywords"] as? String == "")
        #expect(object["nextRun"] as? Int64 == Int64(plan.nextRun.timeIntervalSince1970))
        let run = DotCloudCommand.run(plan.id, requestID: UUID())
        #expect(try run.payload() == run.payload())
        #expect(run.path == "v1/browser/dot/jobs/\(plan.id.uuidString.lowercased())/run")
        #expect(DotCloudCommand.remove(plan.id).method == "DELETE")
        #expect(try DotCloudCommand.state.payload() == nil)
        plan.kind = .github
        plan.keywords = "token=must-not-send"
        #expect(throws: CTOSAccountError.self) { _ = try DotCloudCommand.create(plan).payload() }
        plan.keywords = "swiftlang/swift"
        plan.prompt = String(repeating: "😀", count: 260)
        #expect(plan.validationError() != nil)
        plan.prompt = "Swift changes"
        #expect(plan.validationError() == nil)
        plan.nextRun = .distantFuture
        #expect(plan.validationError() != nil)
    }

    @Test func wireStateIsValidated() throws {
        let state = try DotCloudState.decode(example)
        #expect(state.jobs.first?.cadence == .daily)
        #expect(state.outputs.first?.jobID == state.jobs.first?.id)
        #expect(state.outputs.first?.createdAt.timeIntervalSince1970 == 1_800_000_000)
        #expect(state.canSummarize == true)
        let duplicate = String(decoding: example, as: UTF8.self)
            .replacingOccurrences(of: "RESULT", with: String(repeating: "X", count: 1_801))
        #expect(throws: CTOSAccountError.invalidResponse) { _ = try DotCloudState.decode(Data(duplicate.utf8)) }
    }

    @Test func noPollingBeforeOptInAndNoResultLeakOnAccountChange() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in CloudAccountAPI() })
        let service = CloudService(state: try DotCloudState.decode(example))
        let cloud = DotCloudStore(account: account, vault: vault) { _, _, _ in
            await service.request()
        }
        defer { cloud.stop() }
        await account.signIn(username: "alice", password: "fixture")
        try #require(account.isAuthenticated)
        cloud.start()
        cloud.submit(.state)
        #expect(!cloud.enabled)
        #expect(await service.calls == 0)
        cloud.setEnabled(true)
        try await settled(cloud)
        #expect(cloud.isConnected)
        #expect(cloud.unread == 1)
        #expect(cloud.relayReceipts)
        cloud.setRelayReceipts(false)
        #expect(cloud.receiptContext == nil)
        cloud.markRead()
        cloud.stop()
        #expect(cloud.outputs.isEmpty)
        cloud.start()
        try await settled(cloud)
        #expect(cloud.unread == 0)
        #expect(!cloud.relayReceipts)
        #expect(cloud.outputs.count == 1)
        let access = try #require(cloud.browserAccess())
        #expect(access.current())
        await account.signOut()
        #expect(!access.current() && cloud.browserAccess() == nil)
        await #expect(throws: CancellationError.self) { _ = try await access.connect(UUID()) }
        #expect(cloud.outputs.isEmpty)
        cloud.accountChanged()
        await account.signIn(username: "bob", password: "fixture")
        cloud.accountChanged()
        #expect(!cloud.enabled)
        #expect(cloud.outputs.isEmpty)
        #expect(await service.calls == 2)
    }

    private func settled(_ cloud: DotCloudStore) async throws {
        for _ in 0..<200 where cloud.busy { try await Task.sleep(for: .milliseconds(2)) }
        try #require(!cloud.busy)
    }

    @Test func chatCreatesOnlyReviewedTaskAndWaitsForPiAcknowledgement() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        let draft = DotDraft()
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: f.vault, apiFactory: { _ in CloudAccountAPI() })
        let cloud = DotCloudStore(account: account, vault: f.vault) { _, _, command in
            guard case .create(let plan) = command else { return DotCloudState() }
            #expect(plan.kind == .reminder && plan.prompt == "stretch" && plan.keywords.isEmpty)
            try await Task.sleep(for: .milliseconds(15))
            let job = DotCloudJob(id: plan.id, kind: plan.kind, prompt: plan.prompt, keywords: plan.keywords,
                                  cadence: plan.cadence, nextRun: plan.nextRun, paused: false, lastRun: nil, lastError: nil, summarize: nil)
            return DotCloudState(jobs: [job])
        }
        defer { cloud.stop(); dot.stop(); f.clean() }
        await account.signIn(username: "alice", password: "fixture")
        cloud.start()
        cloud.setEnabled(true)
        try await settled(cloud)
        #expect(draft.actions.handle("Remind me in 15 minutes to stretch", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        try await f.wait { !draft.actions.busy }
        #expect(cloud.jobs.isEmpty && draft.actions.proposal?.pi == true)
        #expect(draft.actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(draft.actions.busy && dot.messages.last?.content.contains("Scheduled") == false)
        try await settled(cloud)
        #expect(dot.jobs.isEmpty && cloud.jobs.count == 1)
        #expect(dot.messages.last?.content.contains("Dot Cloud") == true)
        #expect(!draft.actions.active)
    }

    private let example = Data("""
    {"canSummarize":true,
     "jobs":[{"id":"36200000-0000-0000-0000-000000000001","kind":"github","prompt":"Changes",
              "keywords":"swiftlang/swift","cadence":"daily","nextRun":1800086400,"paused":false}],
     "outputs":[{"id":"36200000-0000-0000-0000-000000000002","jobID":"36200000-0000-0000-0000-000000000001",
                 "prompt":"Changes","text":"RESULT","createdAt":1800000000,"sources":[]}]}
    """.utf8)
}

private actor CloudService {
    let state: DotCloudState
    private(set) var calls = 0
    init(state: DotCloudState) { self.state = state }
    func request() -> DotCloudState { calls += 1; return state }
}

struct CloudAccountAPI: CTOSAccountAPI {
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        .init(user: .init(id: username, username: username, displayName: username, role: .member, scopes: ["browser:session"]),
              session: .init(id: "session", accessToken: String(repeating: "X", count: 44), accessExpiresAt: Date().addingTimeInterval(500),
                             refreshToken: String(repeating: "Y", count: 44), refreshExpiresAt: Date().addingTimeInterval(900)))
    }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse {
        throw CTOSAccountError.forbidden
    }
    func me(accessToken: String) async throws -> HomeSessionInfo { throw CTOSAccountError.forbidden }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse { throw CTOSAccountError.forbidden }
    func logout(refreshToken: String) async throws {}
}
