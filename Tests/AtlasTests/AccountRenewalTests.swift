import Foundation
import Testing
@testable import Atlas

/// Disposable encrypted records and an in-process service. Nothing here contacts
/// the live account service or reads a browser profile.
@Suite("Account renewal", .serialized)
@MainActor
struct AccountRenewalTests {
    @Test func offlineWakePreservesIdentityAndDefersRotationUntilConnected() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        await fixture.api.setOffline(true)
        let original = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        await fixture.store.restore()
        #expect(fixture.store.state == .offline)
        #expect(fixture.store.user?.id == fixture.original.user.id)
        #expect(!fixture.store.isAuthenticated)
        #expect(await fixture.api.rotations == 0)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey)) == original)

        await fixture.api.setOffline(false)
        let result = try await fixture.store.withAuthenticatedSession { _, token in
            token == fixture.rotated.session.accessToken
        }
        #expect(result)
        #expect(fixture.store.isAuthenticated)
        #expect(await fixture.api.rotations == 1)
        let saved = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(!saved.refreshPending)
        #expect(saved.account?.session.refreshExpiresAt == fixture.rotated.session.refreshExpiresAt)
    }

    @Test func closingAViewCannotInterruptOrDuplicateAnInFlightRefresh() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        await fixture.api.hold()
        let caller = Task { await fixture.store.restore() }
        for _ in 0..<1_000 {
            if await fixture.api.waiting { break }
            await Task.yield()
        }
        #expect(await fixture.api.waiting)
        caller.cancel()
        let other = Task {
            try await fixture.store.withAuthenticatedSession { _, token in token == fixture.rotated.session.accessToken }
        }
        await Task.yield()
        let inFlight = fixture.store.prepareForQuit()
        #expect(inFlight != nil)
        await fixture.api.release()
        await inFlight?.value
        await caller.value
        #expect(try await other.value)
        #expect(await fixture.api.rotations == 1)
        #expect(fixture.store.isAuthenticated)
        let saved = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(!saved.refreshPending)
        #expect(saved.account?.session == fixture.rotated.session)
    }

    @Test func quitOnlyPausesNewRotationsUntilCancelled() async throws {
        let fixture = try RenewalFixture()
        defer { fixture.remove() }
        #expect(fixture.store.prepareForQuit() == nil)
        await fixture.store.restore()
        #expect(await fixture.api.rotations == 0)
        fixture.store.cancelQuit()
        await fixture.store.refresh()
        #expect(await fixture.api.rotations == 1)
        #expect(fixture.store.isAuthenticated)
    }
}

@MainActor private struct RenewalFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-renewal-" + UUID().uuidString)
    let vault: EncryptedVault
    let endpoint: CTOSAccountEndpoint
    let api: RenewalAPI
    let store: CTOSAccountStore
    let original: HomeAuthResponse
    let rotated: HomeAuthResponse

    init() throws {
        let user = HomeUser(id: "renewal", username: "alice", displayName: "Alice", role: .member, scopes: ["browser:session"])
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        original = HomeAuthResponse(user: user, session: .init(id: "session",
            accessToken: String(repeating: "A", count: 44), accessExpiresAt: now.addingTimeInterval(-10),
            refreshToken: String(repeating: "B", count: 44), refreshExpiresAt: now.addingTimeInterval(86_400)))
        rotated = HomeAuthResponse(user: user, session: .init(id: "session",
            accessToken: String(repeating: "C", count: 44), accessExpiresAt: now.addingTimeInterval(600),
            refreshToken: String(repeating: "D", count: 44), refreshExpiresAt: now.addingTimeInterval(90 * 86_400)))
        vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
        endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://renewal.fixture.test")))
        let service = RenewalAPI(response: rotated)
        api = service
        store = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in service })
        try vault.write(CTOSAccountRecord(endpoint: endpoint, account: original), key: endpoint.recordKey)
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor RenewalAPI: CTOSAccountAPI {
    let response: HomeAuthResponse
    private var offline = false
    private var held = false
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var rotations = 0
    var waiting: Bool { waiter != nil }

    init(response: HomeAuthResponse) { self.response = response }
    func setOffline(_ value: Bool) { offline = value }
    func hold() { held = true }
    func release() { held = false; waiter?.resume(); waiter = nil }

    func me(accessToken: String) async throws -> HomeSessionInfo {
        throw offline ? CTOSAccountError.offline : CTOSAccountError.unauthorized
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse {
        rotations += 1
        if held { await withCheckedContinuation { waiter = $0 } }
        try Task.checkCancellation()
        return response
    }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        throw CTOSAccountError.invalidCredentials
    }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse {
        throw CTOSAccountError.invalidCredentials
    }
    func logout(refreshToken: String) async throws { throw CTOSAccountError.unauthorized }
}
