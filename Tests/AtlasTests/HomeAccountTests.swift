import CryptoKit
import Foundation
import Security
import Testing
@testable import Atlas

@Suite("Native Home account authentication", .serialized)
struct HomeAccountTests {
    @Test func endpointValidationRejectsNonlocalAndCredentialURLs() throws {
        for value in ["http://localhost:8790", "https://example.com", "https://user:pass@localhost", "https://localhost/token?q=secret", "https://localhost/#token"] {
            #expect(throws: HomeAccountError.self) { _ = try HomeEndpoint(url: #require(URL(string: value)), certificateSHA256: String(repeating: "0", count: 64)) }
        }
        _ = try endpoint()
    }

    @Test func publicCertificateDiscoveryUsesOnlyEligibleSANs() throws {
        let candidates = try LocalHomeDiscovery.readPublicCertificate(at: certificateURL)
        #expect(candidates.contains { $0.url.host == "localhost" })
        #expect(candidates.contains { $0.url.host == "ctos-test.local" })
        #expect(candidates.contains { $0.url.host == "127.0.0.1" })
        #expect(Set(candidates.map(\.certificateSHA256)).count == 1)
    }

    @Test func pinningRequiresTheExactLeafAndHostnameAndValidity() throws {
        let certificate = try testCertificate()
        let digest = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        func trust() throws -> SecTrust {
            var result: SecTrust?
            #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "localhost" as CFString), &result) == errSecSuccess)
            let trust = try #require(result)
            SecTrustSetVerifyDate(trust, Date(timeIntervalSince1970: 1_794_787_200) as CFDate)
            return trust
        }
        let valid = try HomeEndpoint(url: #require(URL(string: "https://localhost:8790")), certificateSHA256: digest)
        #expect(HomePinningDelegate.accepts(trust: try trust(), certificate: certificate, endpoint: valid))
        let wrongPin = try HomeEndpoint(url: valid.url, certificateSHA256: String(repeating: "0", count: 64))
        #expect(!HomePinningDelegate.accepts(trust: try trust(), certificate: certificate, endpoint: wrongPin))
        let wrongHost = try HomeEndpoint(url: #require(URL(string: "https://other.local:8790")), certificateSHA256: digest)
        #expect(!HomePinningDelegate.accepts(trust: try trust(), certificate: certificate, endpoint: wrongHost))
        let expired = try trust()
        SecTrustSetVerifyDate(expired, Date(timeIntervalSince1970: 2_500_000_000) as CFDate)
        #expect(!HomePinningDelegate.accepts(trust: expired, certificate: certificate, endpoint: valid))
    }

    @Test @MainActor func signInPersistsOnlyAnEncryptedRestrictedSession() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        await setup.store.signIn(username: "  Alice  ", password: "fixture-password-123")
        #expect(setup.store.canUseHomeFeatures)
        #expect(setup.store.user?.username == "alice")
        #expect(await api.loginCount == 1)
        let bytes = try Data(contentsOf: setup.vault.recordURL(for: "home-account-session"))
        #expect(bytes.range(of: Data("fixture-password-123".utf8)) == nil)
        #expect(bytes.range(of: Data(String(repeating: "A", count: 48).utf8)) == nil)
        let record = try #require(try setup.vault.read(HomeAccountRecord.self, key: "home-account-session"))
        #expect(record.account?.user.scopes == ["browser:session"])
        #expect(!String(describing: record).contains(String(repeating: "A", count: 48)))
    }

    @Test @MainActor func offlineVerificationKeepsCachedIdentityWithoutConnectedFeatures() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        await setup.store.signIn(username: "alice", password: "fixture-password-123")
        await api.setMeError(.offline)
        await setup.store.refresh()
        #expect(setup.store.state == .offline)
        #expect(setup.store.user?.username == "alice")
        #expect(!setup.store.canUseHomeFeatures)
        #expect(await api.refreshCount == 0)
    }

    @Test @MainActor func lostRefreshAcknowledgementCannotReplayTheOldRefreshToken() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        let response = fixtureResponse(accessExpiry: Date().addingTimeInterval(-10))
        try setup.vault.write(HomeAccountRecord(endpoint: endpoint(), account: response), key: "home-account-session")
        await api.setRefreshError(.offline)
        await setup.store.restore()
        #expect(setup.store.state == .needsSignIn)
        #expect(await api.refreshCount == 1)
        #expect(try setup.vault.read(HomeAccountRecord.self, key: "home-account-session")?.refreshPending == true)
        await setup.store.restore(force: true)
        await setup.store.refresh()
        #expect(await api.refreshCount == 1)
    }

    @Test @MainActor func successfulRefreshRotatesBothTokensAndCommitsBeforeConnectedState() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        try setup.vault.write(HomeAccountRecord(endpoint: endpoint(), account: fixtureResponse(accessExpiry: Date().addingTimeInterval(-10))), key: "home-account-session")
        await setup.store.restore()
        #expect(setup.store.canUseHomeFeatures)
        let record = try #require(try setup.vault.read(HomeAccountRecord.self, key: "home-account-session"))
        #expect(record.account?.session.accessToken == String(repeating: "C", count: 48))
        #expect(record.account?.session.refreshToken == String(repeating: "D", count: 48))
        #expect(!record.refreshPending)
    }

    @Test @MainActor func offlineSignOutRemovesLocalAccessAndRetainsOnlyPendingRevocation() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        await setup.store.signIn(username: "alice", password: "fixture-password-123")
        await api.setLogoutError(.offline)
        await setup.store.signOut()
        #expect(setup.store.user == nil && !setup.store.canUseHomeFeatures)
        #expect(setup.store.hasPendingRevocation)
        let pending = try #require(try setup.vault.read(HomeAccountRecord.self, key: "home-account-session"))
        #expect(pending.account == nil && pending.pendingRevocation != nil)
        await api.setLogoutError(nil)
        await setup.store.finishSignOut()
        #expect(!setup.store.hasPendingRevocation)
        #expect(try setup.vault.read(HomeAccountRecord.self, key: "home-account-session") == nil)
    }

    @Test @MainActor func lockedRestoreDoesNotInitiateOSAuthorizationOrDeleteTheSession() async throws {
        let api = HomeAPIFixture()
        let setup = try makeStore(api: api)
        defer { setup.cleanUp() }
        try setup.vault.write(HomeAccountRecord(endpoint: endpoint(), account: fixtureResponse()), key: "home-account-session")
        let before = try Data(contentsOf: setup.vault.recordURL(for: "home-account-session"))
        setup.keys.isLocked = true
        let locked = EncryptedVault(directory: setup.directory, keyStore: setup.keys)
        let store = HomeAccountStore(vault: locked, discovery: HomeDiscoveryFixture(endpoints: [try endpoint()]), invitations: HomeInvitationsFixture(), apiFactory: { _ in api })
        await store.restore()
        #expect(store.state == .storageLocked)
        #expect(try Data(contentsOf: setup.vault.recordURL(for: "home-account-session")) == before)
        #expect(await api.meCount == 0)
    }

    @Test @MainActor func firstAccountCreationConsumesTheInvitationOnlyAfterConfirmation() async throws {
        let api = HomeAPIFixture()
        let invitations = HomeInvitationsFixture(invitation: fixtureInvitation())
        let setup = try makeStore(api: api, invitations: invitations)
        defer { setup.cleanUp() }
        await setup.store.prepareSignIn()
        #expect(setup.store.hasInvitation)
        await setup.store.createAccount(username: "alice", password: "fixture-password-123", displayName: "Alice")
        #expect(setup.store.canUseHomeFeatures)
        #expect(await api.registerCount == 1)
        #expect(await invitations.removals == 1)
        #expect(!setup.store.hasInvitation)
    }

    @Test @MainActor func usernameConflictPreservesInvitationAndRegistrationIsNotRetried() async throws {
        let api = HomeAPIFixture()
        await api.setRegisterError(.usernameUnavailable)
        let invitations = HomeInvitationsFixture(invitation: fixtureInvitation())
        let setup = try makeStore(api: api, invitations: invitations)
        defer { setup.cleanUp() }
        await setup.store.createAccount(username: "alice", password: "fixture-password-123", displayName: "Alice")
        #expect(await api.registerCount == 1)
        #expect(await invitations.removals == 0)
        #expect(!setup.store.canUseHomeFeatures)
    }

    @Test @MainActor func unconfirmedRegistrationSuggestsSignInAndNeverReplaysAutomatically() async throws {
        let api = HomeAPIFixture()
        await api.setRegisterError(.serviceUnavailable)
        let setup = try makeStore(api: api, invitations: HomeInvitationsFixture(invitation: fixtureInvitation()))
        defer { setup.cleanUp() }
        await setup.store.createAccount(username: "alice", password: "fixture-password-123", displayName: "Alice")
        #expect(setup.store.registrationMayHaveCompleted)
        #expect(await api.registerCount == 1)
        #expect(setup.store.message?.contains("Try signing in") == true)
    }

    @Test func invitationFilesRequirePrivatePermissionsAndPreserveNewerInvitations() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("invite.json")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let first = fixtureInvitation()
        try encoder.encode(first).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let loader = HomeInvitationLoader(fileURL: file)
        #expect(try await loader.load()?.inviteToken == first.inviteToken)
        let second = HomeInvitation(version: 1, inviteToken: String(repeating: "Z", count: 48), expiresAt: first.expiresAt, role: .member, scopes: ["browser:session"])
        try encoder.encode(second).write(to: file)
        try await loader.removeIfUnchanged(first)
        #expect(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await #expect(throws: HomeAccountError.self) { try await loader.load() }
    }

    @Test func nativeTransportKeepsTokensOutOfURLsAndWebsiteHeaders() async throws {
        let response = fixtureResponse()
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        HomeHTTPFixture.configure([
            .init(status: 200, body: try encoder.encode(response)),
            .init(status: 200, body: try encoder.encode(HomeSessionInfo(user: response.user, session: .init(id: response.session.id, accessExpiresAt: response.session.accessExpiresAt, refreshExpiresAt: response.session.refreshExpiresAt)))),
            .init(status: 200, body: try encoder.encode(fixtureResponse(rotated: true))),
            .init(status: 204, body: Data())
        ])
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [HomeHTTPFixture.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = HomeAuthClient(endpoint: try endpoint(), testSession: session)
        _ = try await client.login(username: "alice", password: "fixture-password-123", deviceName: "Fixture Mac")
        _ = try await client.me(accessToken: response.session.accessToken)
        _ = try await client.refresh(refreshToken: response.session.refreshToken)
        try await client.logout(refreshToken: response.session.refreshToken)
        let requests = HomeHTTPFixture.requests
        #expect(requests.count == 4)
        #expect(requests[0].request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].request.value(forHTTPHeaderField: "Authorization") == "Bearer " + response.session.accessToken)
        #expect(requests[2].request.value(forHTTPHeaderField: "Authorization") == nil)
        for captured in requests {
            #expect(captured.request.url?.query == nil)
            #expect(captured.request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(captured.request.value(forHTTPHeaderField: "Origin") == nil)
        }
        #expect(String(decoding: requests[0].body, as: UTF8.self).contains("fixture-password-123"))
        #expect(!String(decoding: requests[2].body, as: UTF8.self).contains("fixture-password-123"))
    }

    @Test func badCredentialsRedirectAndOversizedResponsesFailClosed() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [HomeHTTPFixture.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = HomeAuthClient(endpoint: try endpoint(), testSession: session)
        HomeHTTPFixture.configure([.init(status: 401, body: Data())])
        await #expect(throws: HomeAccountError.invalidCredentials) { try await client.login(username: "alice", password: "fixture-password-123", deviceName: "Fixture") }
        HomeHTTPFixture.configure([.init(status: 302, body: Data(), headers: ["Location": "https://example.com/"])])
        await #expect(throws: HomeAccountError.redirectRejected) { try await client.me(accessToken: String(repeating: "A", count: 48)) }
        #expect(HomeHTTPFixture.requests.count == 1)
        HomeHTTPFixture.configure([.init(status: 200, body: Data(), headers: ["Content-Length": "1048577"])])
        await #expect(throws: HomeAccountError.responseTooLarge) { try await client.me(accessToken: String(repeating: "A", count: 48)) }
    }

    private var certificateURL: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/HomeTestCertificate.pem") }
    private func testCertificate() throws -> SecCertificate {
        let text = try String(contentsOf: certificateURL, encoding: .utf8)
        let base = text.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "").replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
        let data = try #require(Data(base64Encoded: base, options: .ignoreUnknownCharacters))
        return try #require(SecCertificateCreateWithData(nil, data as CFData))
    }
    private func endpoint() throws -> HomeEndpoint { try HomeEndpoint(url: #require(URL(string: "https://localhost:8790")), certificateSHA256: String(repeating: "0", count: 64)) }
    @MainActor private func makeStore(api: HomeAPIFixture, invitations: HomeInvitationsFixture = HomeInvitationsFixture()) throws -> HomeAuthSetup {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: directory, keyStore: keys)
        let discovery = HomeDiscoveryFixture(endpoints: [try endpoint()])
        return HomeAuthSetup(store: HomeAccountStore(vault: vault, discovery: discovery, invitations: invitations, apiFactory: { _ in api }), vault: vault, keys: keys, directory: directory)
    }
}

@MainActor private struct HomeAuthSetup {
    let store: HomeAccountStore
    let vault: EncryptedVault
    let keys: MemoryVaultKeyStore
    let directory: URL
    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}
private struct HomeDiscoveryFixture: HomeEndpointDiscovering {
    let endpoints: [HomeEndpoint]
    func candidates() async throws -> [HomeEndpoint] { endpoints }
}
private actor HomeInvitationsFixture: HomeInvitationLoading {
    var invitation: HomeInvitation?
    var removals = 0
    init(invitation: HomeInvitation? = nil) { self.invitation = invitation }
    func load() async throws -> HomeInvitation? { invitation }
    func removeIfUnchanged(_ value: HomeInvitation) async throws { if value.inviteToken == invitation?.inviteToken { invitation = nil; removals += 1 } }
}
private actor HomeAPIFixture: HomeAccountAPI {
    var loginCount = 0; var registerCount = 0; var refreshCount = 0; var meCount = 0
    var meError: HomeAccountError?; var refreshError: HomeAccountError?; var logoutError: HomeAccountError?; var registerError: HomeAccountError?
    func setMeError(_ error: HomeAccountError?) { meError = error }
    func setRefreshError(_ error: HomeAccountError?) { refreshError = error }
    func setLogoutError(_ error: HomeAccountError?) { logoutError = error }
    func setRegisterError(_ error: HomeAccountError?) { registerError = error }
    func checkHealth() async throws {}
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse { loginCount += 1; return fixtureResponse() }
    func register(inviteToken: String, username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse { registerCount += 1; if let registerError { throw registerError }; return fixtureResponse() }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        meCount += 1; if let meError { throw meError }
        let value = fixtureResponse()
        return HomeSessionInfo(user: value.user, session: .init(id: value.session.id, accessExpiresAt: value.session.accessExpiresAt, refreshExpiresAt: value.session.refreshExpiresAt))
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse { refreshCount += 1; if let refreshError { throw refreshError }; return fixtureResponse(rotated: true) }
    func logout(refreshToken: String) async throws { if let logoutError { throw logoutError } }
}
private func fixtureResponse(accessExpiry: Date = Date().addingTimeInterval(600), rotated: Bool = false) -> HomeAuthResponse {
    HomeAuthResponse(user: HomeUser(id: "fixture-user", username: "alice", displayName: "Alice", role: .admin, scopes: ["browser:session"]),
        session: HomeSessionCredentials(id: "fixture-session", accessToken: String(repeating: rotated ? "C" : "A", count: 48), accessExpiresAt: accessExpiry,
            refreshToken: String(repeating: rotated ? "D" : "B", count: 48), refreshExpiresAt: Date().addingTimeInterval(30 * 86_400)))
}
private func fixtureInvitation() -> HomeInvitation { HomeInvitation(version: 1, inviteToken: String(repeating: "I", count: 48), expiresAt: Date().addingTimeInterval(1_800), role: .admin, scopes: ["browser:session"]) }

private final class HomeHTTPFixture: URLProtocol, @unchecked Sendable {
    struct Reply { var status: Int; var body: Data; var headers: [String: String] = [:] }
    struct Captured { var request: URLRequest; var body: Data }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var captured: [Captured] = []
    static var requests: [Captured] { lock.withLock { captured } }
    static func configure(_ values: [Reply]) { lock.withLock { replies = values; captured = [] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable { let count = stream.read(&bytes, maxLength: bytes.count); if count <= 0 { break }; body.append(contentsOf: bytes.prefix(count)) }
        }
        let reply = Self.lock.withLock { Self.captured.append(Captured(request: request, body: body)); return Self.replies.removeFirst() }
        var headers = reply.headers; headers["Content-Type"] = "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
