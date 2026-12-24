import CryptoKit
import Foundation
import Testing
@testable import Atlas

/// Every endpoint, credential and record in this suite is synthetic. No public
/// server, local Home service, standard defaults or production Keychain is used.
@Suite("Online ctOS account isolation", .serialized)
struct CTOSAccountTests {
    @Test @MainActor func externalSignInPersistsAndStaleOrWrongPrincipalResponsesAreRevoked() async throws {
        let api = OnlineAPIFixture(), fixture = try OnlineAccountFixture(api: OnlineAPIFixture())
        defer { fixture.cleanUp() }
        let store = CTOSAccountStore(endpoint: fixture.endpoint, vault: fixture.vault, apiFactory: { _ in api })
        let context = store.authenticationContext
        let alice = onlineResponse(username: "alice")
        try await store.acceptExternalAuthentication(alice, context: context, expectedUserID: nil)
        #expect(store.isAuthenticated && store.user?.id == alice.user.id)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey)?.account?.user.id == alice.user.id)
        let original = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        let bob = onlineResponse(username: "bob")
        do { try await store.acceptExternalAuthentication(bob, context: context, expectedUserID: nil); Issue.record("Stale external response accepted") }
        catch { }
        #expect(await api.wasRevoked(bob.session.refreshToken))
        #expect(store.user?.id == alice.user.id)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey)) == original)
        do { try await store.acceptExternalAuthentication(bob, context: store.authenticationContext, expectedUserID: alice.user.id); Issue.record("Wrong linked principal accepted") }
        catch { }
        #expect(store.user?.id == alice.user.id)
    }

    @Test func httpsOriginsAreNormalizedAndSeparatedWithoutCredentialURLs() throws {
        for text in ["http://accounts.fixture.test", "https://user:password@accounts.fixture.test", "https://accounts.fixture.test/base", "https://accounts.fixture.test/?secret=value", "https://accounts.fixture.test/#secret", "https://accounts.fixture.test:0", "https://accounts.fixture.test:65536"] {
            #expect(throws: CTOSAccountError.invalidEndpoint) { _ = try CTOSAccountEndpoint(url: #require(URL(string: text))) }
        }
        let canonical = try onlineEndpoint()
        let alias = try CTOSAccountEndpoint(url: #require(URL(string: "https://ACCOUNTS-A.FIXTURE.TEST:443/")))
        #expect(canonical == alias && canonical.recordKey == alias.recordKey)
        let otherHost = try onlineEndpoint("https://accounts-b.fixture.test")
        let otherPort = try onlineEndpoint("https://accounts-a.fixture.test:9443")
        #expect(canonical.recordKey != otherHost.recordKey && canonical.recordKey != otherPort.recordKey)
        #expect(canonical.recordKey != "home-account-session")
        #expect(!canonical.recordKey.contains("fixture.test"))
    }

    @Test @MainActor func encryptedSignInPreservesExistingHomeAndAvatarRecords() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        let homeEndpoint = try HomeEndpoint(url: #require(URL(string: "https://localhost:8790")), certificateSHA256: String(repeating: "0", count: 64))
        try fixture.vault.write(HomeAccountRecord(endpoint: homeEndpoint, account: onlineResponse(username: "alice")), key: "home-account-session")
        let avatarKey = ProfileAvatarStore.recordKey(for: "online-fixture-alice")
        let image = Data("synthetic image bytes retained without decoding".utf8)
        try fixture.vault.write(ProfileAvatarRecord(version: 1, scope: ProfileAvatarStore.scope(for: "online-fixture-alice"), imageData: image, updatedAt: Date()), key: avatarKey)
        let homeBefore = try Data(contentsOf: fixture.vault.recordURL(for: "home-account-session"))
        let avatarBefore = try Data(contentsOf: fixture.vault.recordURL(for: avatarKey))
        await fixture.store.signIn(username: "  Alice  ", password: onlinePassword)
        #expect(fixture.store.isAuthenticated && fixture.store.user?.username == "alice")
        #expect(await api.loginCount == 1)
        let encrypted = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        #expect(encrypted.range(of: Data(onlinePassword.utf8)) == nil)
        #expect(encrypted.range(of: Data(onlineResponse(username: "alice").session.accessToken.utf8)) == nil)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: "home-account-session")) == homeBefore)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: avatarKey)) == avatarBefore)
        let saved = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(saved.endpoint == fixture.endpoint && saved.account?.user.scopes == ["browser:session"])
        #expect(fixture.keys.creationCount == 1)
        #expect(!String(describing: saved).contains(saved.account?.session.accessToken ?? "not a token"))
    }

    @Test @MainActor func publicRegistrationNeedsNoHouseholdInvitationAndIsNeverReplayedAfterAmbiguity() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        await fixture.store.register(username: "alice", password: onlinePassword, displayName: "Alice Online")
        #expect(fixture.store.isAuthenticated && fixture.store.user?.title == "Alice Online")
        #expect(await api.registerCount == 1)
        await fixture.store.signOut()
        await api.setRegisterError(.unavailable)
        await fixture.store.register(username: "carol", password: onlinePassword, displayName: "Carol")
        #expect(fixture.store.registrationMayHaveCompleted && !fixture.store.isAuthenticated)
        #expect(fixture.store.message?.contains("Try signing in") == true)
        await fixture.store.restore(force: true)
        await fixture.store.refresh()
        #expect(await api.registerCount == 2)
    }

    @Test @MainActor func unconfiguredAccountNeverConstructsANetworkClient() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        let store = CTOSAccountStore(endpoint: nil, vault: fixture.vault, apiFactory: { _ in
            Issue.record("Unconfigured accounts must not create a client")
            return api
        })
        await store.restore()
        await store.signIn(username: "alice", password: onlinePassword)
        await store.register(username: "alice", password: onlinePassword, displayName: "Alice")
        #expect(!store.isConfigured && !store.isAuthenticated && store.state == .unconfigured)
        #expect(store.user == nil && store.message != nil)
        #expect(await api.loginCount == 0)
    }

    @Test @MainActor func anotherOriginCannotRestoreOrSendTheSavedCredential() async throws {
        let firstAPI = OnlineAPIFixture(), otherAPI = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: firstAPI)
        defer { fixture.cleanUp() }
        await fixture.store.signIn(username: "alice", password: onlinePassword)
        let original = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        let otherEndpoint = try onlineEndpoint("https://accounts-b.fixture.test")
        let other = CTOSAccountStore(endpoint: otherEndpoint, vault: fixture.vault, apiFactory: { _ in otherAPI })
        await other.restore()
        #expect(other.user == nil && !other.isAuthenticated)
        #expect(await otherAPI.meCount == 0)
        #expect(await otherAPI.refreshCount == 0)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey)) == original)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: otherEndpoint.recordKey) == nil)
    }

    @Test @MainActor func mismatchedOriginInsideAnEncryptedRecordFailsBeforeAnyTokenIsSent() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        let otherEndpoint = try onlineEndpoint("https://accounts-b.fixture.test")
        try fixture.vault.write(CTOSAccountRecord(endpoint: otherEndpoint, account: onlineResponse(username: "alice")), key: fixture.endpoint.recordKey)
        let before = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        await fixture.store.restore()
        #expect(fixture.store.user == nil && !fixture.store.isAuthenticated)
        #expect(await api.meCount == 0)
        #expect(await api.refreshCount == 0)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey)) == before)
    }

    @Test @MainActor func lockedRestorePreservesCiphertextWithoutRemoteVerificationOrReplacingAKey() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        try fixture.vault.write(CTOSAccountRecord(endpoint: fixture.endpoint, account: onlineResponse(username: "alice")), key: fixture.endpoint.recordKey)
        let before = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey))
        fixture.keys.isLocked = true
        let locked = EncryptedVault(directory: fixture.directory, keyStore: fixture.keys)
        let store = CTOSAccountStore(endpoint: fixture.endpoint, vault: locked, apiFactory: { _ in api })
        await store.restore()
        #expect(store.state == .storageLocked && store.user == nil)
        #expect(await api.meCount == 0)
        #expect(await api.refreshCount == 0)
        #expect(fixture.keys.creationCount == 1)
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.recordKey)) == before)
    }

    @Test @MainActor func lostRefreshAcknowledgementIsRecordedBeforeSendingAndNeverReplayed() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        try fixture.vault.write(CTOSAccountRecord(endpoint: fixture.endpoint, account: onlineResponse(username: "alice", accessExpiry: Date().addingTimeInterval(-10))), key: fixture.endpoint.recordKey)
        await api.setRefreshError(.offline)
        await fixture.store.restore()
        #expect(fixture.store.state == .needsSignIn && !fixture.store.isAuthenticated)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey)?.refreshPending == true)
        #expect(await api.refreshCount == 1)
        await fixture.store.restore(force: true)
        await fixture.store.refresh()
        #expect(await api.refreshCount == 1)
    }

    @Test(arguments: ["access", "refresh", "both"])
    @MainActor func refreshRequiresBothNewTokensAndPreservesPendingIntentOnInvalidRotation(_ unchanged: String) async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        try fixture.vault.write(CTOSAccountRecord(endpoint: fixture.endpoint, account: onlineResponse(username: "alice", accessExpiry: Date().addingTimeInterval(-10))), key: fixture.endpoint.recordKey)
        let old = onlineResponse(username: "alice"), rotated = onlineResponse(username: "alice", rotated: true)
        let credentials = HomeSessionCredentials(id: old.session.id,
            accessToken: unchanged == "access" || unchanged == "both" ? old.session.accessToken : rotated.session.accessToken,
            accessExpiresAt: rotated.session.accessExpiresAt,
            refreshToken: unchanged == "refresh" || unchanged == "both" ? old.session.refreshToken : rotated.session.refreshToken,
            refreshExpiresAt: rotated.session.refreshExpiresAt)
        await api.setRefreshResponse(HomeAuthResponse(user: old.user, session: credentials))
        await fixture.store.restore()
        #expect(fixture.store.state == .needsSignIn && !fixture.store.isAuthenticated)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey)?.refreshPending == true)
        await fixture.store.refresh()
        #expect(await api.refreshCount == 1)
    }

    @Test @MainActor func successfulRotationCommitsTheNewPairAndClearsPendingIntent() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        let original = onlineResponse(username: "alice", accessExpiry: Date().addingTimeInterval(-10))
        try fixture.vault.write(CTOSAccountRecord(endpoint: fixture.endpoint, account: original), key: fixture.endpoint.recordKey)
        await fixture.store.restore()
        let record = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(fixture.store.isAuthenticated && !record.refreshPending)
        #expect(record.account?.session.id == original.session.id)
        #expect(record.account?.session.accessToken != original.session.accessToken)
        #expect(record.account?.session.refreshToken != original.session.refreshToken)
        #expect(await api.refreshCount == 1)
    }

    @Test @MainActor func mePersistsServerExpiryMetadataAndOfflineVerificationKeepsOnlyCachedIdentity() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        await fixture.store.signIn(username: "alice", password: onlinePassword)
        let expires = Date().addingTimeInterval(150)
        let refreshExpires = Date().addingTimeInterval(86_400)
        let response = onlineResponse(username: "alice")
        await api.setMeResponse(HomeSessionInfo(user: response.user, session: .init(id: response.session.id, accessExpiresAt: expires, refreshExpiresAt: refreshExpires)))
        await fixture.store.refresh()
        let saved = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(abs(try #require(saved.account?.session.accessExpiresAt).timeIntervalSince(expires)) < 0.001)
        #expect(abs(try #require(saved.account?.session.refreshExpiresAt).timeIntervalSince(refreshExpires)) < 0.001)
        await api.setMeError(.offline)
        await fixture.store.refresh()
        #expect(fixture.store.state == .offline && !fixture.store.isAuthenticated && fixture.store.user?.username == "alice")
        #expect(await api.refreshCount == 0)
    }

    @Test @MainActor func offlineSignOutRemovesLocalAccessAndPersistsOnlyRevocationUntilConfirmed() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        await fixture.store.signIn(username: "alice", password: onlinePassword)
        await api.setLogoutError(.offline)
        await fixture.store.signOut()
        #expect(fixture.store.user == nil && !fixture.store.isAuthenticated && fixture.store.hasPendingRevocation)
        let pending = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(pending.account == nil && pending.pendingRevocation != nil)
        await fixture.store.signIn(username: "bob", password: onlinePassword)
        #expect(await api.loginCount == 1)
        await api.setLogoutError(nil)
        await fixture.store.finishSignOut()
        #expect(!fixture.store.hasPendingRevocation)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey) == nil)
    }

    @Test @MainActor func canceledLateSignInCannotOverwriteANewerSessionAndRevokesItsOwnResponse() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        await api.holdNextLogin()
        let stale = Task { await fixture.store.signIn(username: "alice", password: onlinePassword) }
        for _ in 0..<500 { if await api.hasHeldLogin { break }; await Task.yield() }
        #expect(await api.hasHeldLogin)
        fixture.store.cancelAuthentication(); stale.cancel()
        await fixture.store.signIn(username: "bob", password: onlinePassword)
        await api.releaseHeldLogin()
        await stale.value
        #expect(fixture.store.isAuthenticated && fixture.store.user?.username == "bob")
        let record = try #require(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey))
        #expect(record.account?.user.username == "bob")
        #expect(await api.wasRevoked(onlineResponse(username: "alice").session.refreshToken))
        #expect(await !api.wasRevoked(onlineResponse(username: "bob").session.refreshToken))
    }

    @Test @MainActor func offlineCanceledSignInHasADurableCleanupQueueSeparateFromTheNewSession() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        await api.holdNextLogin()
        let stale = Task { await fixture.store.signIn(username: "alice", password: onlinePassword) }
        for _ in 0..<500 { if await api.hasHeldLogin { break }; await Task.yield() }
        #expect(await api.hasHeldLogin)
        fixture.store.cancelAuthentication(); stale.cancel()
        await fixture.store.signIn(username: "bob", password: onlinePassword)
        await api.setLogoutError(.offline)
        await api.releaseHeldLogin()
        await stale.value
        let queue = try #require(try fixture.vault.read(CTOSAccountCleanupQueue.self, key: fixture.endpoint.cleanupRecordKey))
        #expect(queue.endpoint == fixture.endpoint && queue.revocations.count == 1)
        #expect(queue.revocations.first?.sessionID == onlineResponse(username: "alice").session.id)
        let encrypted = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.cleanupRecordKey))
        #expect(encrypted.range(of: Data(onlineResponse(username: "alice").session.refreshToken.utf8)) == nil)
        #expect(fixture.store.isAuthenticated && fixture.store.user?.username == "bob")
        let restored = CTOSAccountStore(endpoint: fixture.endpoint,
            vault: EncryptedVault(directory: fixture.directory, keyStore: fixture.keys), apiFactory: { _ in api })
        await restored.restore()
        #expect(restored.isAuthenticated && restored.user?.username == "bob" && restored.pendingCleanupCount == 1)
        await api.setLogoutError(nil)
        await restored.retryPendingCleanup()
        #expect(restored.pendingCleanupCount == 0 && restored.isAuthenticated)
        #expect(try fixture.vault.read(CTOSAccountCleanupQueue.self, key: fixture.endpoint.cleanupRecordKey) == nil)
        #expect(try fixture.vault.read(CTOSAccountRecord.self, key: fixture.endpoint.recordKey)?.account?.user.username == "bob")
        #expect(await api.wasRevoked(onlineResponse(username: "alice").session.refreshToken))
        #expect(await !api.wasRevoked(onlineResponse(username: "bob").session.refreshToken))
    }

    @Test @MainActor func cleanupQueueCannotSendCredentialsToAnotherOrigin() async throws {
        let api = OnlineAPIFixture()
        let fixture = try OnlineAccountFixture(api: api)
        defer { fixture.cleanUp() }
        let other = try onlineEndpoint("https://accounts-b.fixture.test")
        let response = onlineResponse(username: "alice")
        let wrongQueue = CTOSAccountCleanupQueue(endpoint: other, revocations: [.init(sessionID: response.session.id, refreshToken: response.session.refreshToken)])
        try fixture.vault.write(wrongQueue, key: fixture.endpoint.cleanupRecordKey)
        let before = try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.cleanupRecordKey))
        await fixture.store.retryPendingCleanup()
        #expect(await !api.wasRevoked(response.session.refreshToken))
        #expect(try Data(contentsOf: fixture.vault.recordURL(for: fixture.endpoint.cleanupRecordKey)) == before)
        #expect(fixture.store.cleanupMessage != nil)
    }

    @Test func transportUsesConfiguredHTTPSOriginAndNeverSendsAnInvitationOrWebsiteCredentials() async throws {
        let response = onlineResponse(username: "alice")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        OnlineHTTPFixture.configure([
            .init(status: 200, body: try encoder.encode(response)),
            .init(status: 200, body: try encoder.encode(response)),
            .init(status: 200, body: try encoder.encode(HomeSessionInfo(user: response.user, session: .init(id: response.session.id, accessExpiresAt: response.session.accessExpiresAt, refreshExpiresAt: response.session.refreshExpiresAt)))),
            .init(status: 200, body: try encoder.encode(onlineResponse(username: "alice", rotated: true))),
            .init(status: 204, body: Data())
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OnlineHTTPFixture.self]; configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = CTOSAccountClient(endpoint: try onlineEndpoint(), testSession: session)
        _ = try await client.register(username: "alice", password: onlinePassword, displayName: "Alice", deviceName: "Synthetic Mac")
        _ = try await client.login(username: "alice", password: onlinePassword, deviceName: "Synthetic Mac")
        _ = try await client.me(accessToken: response.session.accessToken)
        _ = try await client.refresh(refreshToken: response.session.refreshToken)
        try await client.logout(refreshToken: response.session.refreshToken)
        let captured = OnlineHTTPFixture.requests
        #expect(captured.count == 5)
        for item in captured {
            #expect(item.request.url?.scheme == "https" && item.request.url?.host == "accounts-a.fixture.test")
            #expect(item.request.url?.query == nil && item.request.url?.user == nil)
            #expect(item.request.value(forHTTPHeaderField: "Cookie") == nil && item.request.value(forHTTPHeaderField: "Origin") == nil)
            #expect(item.request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        }
        let registration = try #require(JSONSerialization.jsonObject(with: captured[0].body) as? [String: Any])
        #expect(Set(registration.keys) == ["username", "password", "displayName", "deviceName"])
        #expect(captured[0].request.value(forHTTPHeaderField: "Authorization") == nil && captured[1].request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(captured[2].request.value(forHTTPHeaderField: "Authorization") == "Bearer " + response.session.accessToken)
        #expect(captured[3].request.value(forHTTPHeaderField: "Authorization") == nil && captured[4].request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func dotBrowserUsesConfiguredAccountTransport() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnlineHTTPFixture.self]
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = CTOSAccountClient(endpoint: try onlineEndpoint(), testSession: session)
        let id = UUID()
        let token = String(repeating: "A", count: 44)
        let request = try await client.dotStreamRequest(bearer: token)
        #expect(request.url?.absoluteString == "wss://accounts-a.fixture.test/v1/browser/dot/browser/stream")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        #expect(!request.httpShouldHandleCookies && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        await #expect(throws: CTOSAccountError.unauthorized) { _ = try await client.dotStreamRequest(bearer: token + "\n") }
        let events = try await client.dotEventRequest(bearer: token)
        #expect(events.url?.absoluteString == "wss://accounts-a.fixture.test/v1/browser/dot/events")
        #expect(events.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        #expect(!events.httpShouldHandleCookies && events.httpBody == nil)
        #expect(events.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        await #expect(throws: CTOSAccountError.unauthorized) { _ = try await client.dotEventRequest(bearer: token + "\n") }
        let key = id.uuidString.lowercased()
        OnlineHTTPFixture.configure([.init(status: 200, body: try JSONEncoder().encode(["session": key]))])
        try await client.closeDotBrowser(id, bearer: token)
        let capture = try #require(OnlineHTTPFixture.requests.first)
        #expect(capture.request.url?.absoluteString == "https://accounts-a.fixture.test/v1/browser/dot/browser")
        #expect(capture.request.httpMethod == "POST")
        #expect(capture.request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(capture.request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        let payload = try #require(JSONSerialization.jsonObject(with: capture.body) as? [String: String])
        #expect(payload == ["session": id.uuidString.lowercased(), "op": "close"])
        let expired = try JSONEncoder().encode(["session": key, "error": "expired"])
        OnlineHTTPFixture.configure([.init(status: 200, body: expired)])
        try await client.closeDotBrowser(id, bearer: token)
        for invalid in [[:], ["session": UUID().uuidString], ["session": key, "error": "busy"]] {
            OnlineHTTPFixture.configure([.init(status: 200, body: try JSONEncoder().encode(invalid))])
            await #expect(throws: CTOSAccountError.invalidResponse) { try await client.closeDotBrowser(id, bearer: token) }
        }
    }

    @Test func transportRejectsRedirectsOversizedRepliesAndInvalidCredentialsWithoutRetry() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [OnlineHTTPFixture.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = CTOSAccountClient(endpoint: try onlineEndpoint(), testSession: session)
        OnlineHTTPFixture.configure([.init(status: 302, body: Data(), headers: ["Location": "https://other.fixture.test/"])])
        await #expect(throws: CTOSAccountError.redirectRejected) { try await client.login(username: "alice", password: onlinePassword, deviceName: "Synthetic Mac") }
        #expect(OnlineHTTPFixture.requests.count == 1)
        OnlineHTTPFixture.configure([.init(status: 200, body: Data(), headers: ["Content-Length": "1048577"])])
        await #expect(throws: CTOSAccountError.responseTooLarge) { try await client.me(accessToken: onlineResponse(username: "alice").session.accessToken) }
        #expect(OnlineHTTPFixture.requests.count == 1)
        OnlineHTTPFixture.configure([.init(status: 401, body: Data())])
        await #expect(throws: CTOSAccountError.invalidCredentials) { try await client.login(username: "alice", password: onlinePassword, deviceName: "Synthetic Mac") }
        #expect(OnlineHTTPFixture.requests.count == 1)
    }

    @Test func passkeyProofStaysInTheNativeExchangeAndCannotCrossOrigins() async throws {
        let flowID = String(repeating: "A", count: 43)
        OnlineHTTPFixture.configure([
            .init(status: 200, body: Data("{\"flowId\":\"\(flowID)\"}".utf8)),
            .init(status: 200, body: Data("{\"status\":\"pending\"}".utf8))
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OnlineHTTPFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CTOSAccountClient(endpoint: try onlineEndpoint(), testSession: session)
        let foreign = CTOSAccountClient(endpoint: try onlineEndpoint("https://accounts-b.fixture.test"), testSession: session)
        let flow = try await client.startPasskeySignIn(username: "alice")
        #expect(flow.verificationURL.absoluteString == "https://accounts-a.fixture.test/v1/browser/passkeys/verify#\(flowID)")
        await #expect(throws: CTOSAccountError.invalidEndpoint) { try await foreign.exchangePasskey(flow) }
        let response = try await client.exchangePasskey(flow)
        #expect(response.status == .pending && response.account == nil)
        let captured = OnlineHTTPFixture.requests
        #expect(captured.count == 2)
        let start = try #require(JSONSerialization.jsonObject(with: captured[0].body) as? [String: String])
        let exchange = try #require(JSONSerialization.jsonObject(with: captured[1].body) as? [String: String])
        let verifier = try #require(exchange["codeVerifier"])
        let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(start == ["kind": "signIn", "username": "alice", "codeChallenge": expected])
        #expect(exchange["flowId"] == flowID && verifier.utf8.count == 43)
        #expect(!flow.verificationURL.absoluteString.contains(verifier))
        #expect(captured.allSatisfy { $0.request.url?.query == nil && $0.request.url?.fragment == nil })
    }

    @Test func passkeyEnrollmentDistinguishesPasswordFailureAndTemporaryService() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OnlineHTTPFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let temporary = CTOSAccountClient(endpoint: try onlineEndpoint("https://temporary-fixture.trycloudflare.com"), testSession: session)
        let client = CTOSAccountClient(endpoint: try onlineEndpoint(), testSession: session)
        OnlineHTTPFixture.configure([.init(status: 404, body: Data()), .init(status: 403, body: Data()), .init(status: 401, body: Data())])
        #expect(await temporary.passkeyAvailability() == .stableAddressRequired)
        #expect(OnlineHTTPFixture.requests.isEmpty)
        #expect(await client.passkeyAvailability() == .unavailable)
        let token = onlineResponse(username: "alice").session.accessToken
        await #expect(throws: CTOSPasskeyError.passwordRejected) {
            try await client.startPasskeyRegistration(name: "Test key", password: onlinePassword, bearer: token)
        }
        await #expect(throws: CTOSAccountError.unauthorized) {
            try await client.removePasskey(id: UUID(), password: onlinePassword, bearer: token)
        }
        let captured = OnlineHTTPFixture.requests
        #expect(captured.count == 3)
        #expect(captured[0].request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(captured.dropFirst().allSatisfy { $0.request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token })
    }
}

private let onlinePassword = "synthetic-test-password-123!"
private func onlineEndpoint(_ text: String = "https://accounts-a.fixture.test") throws -> CTOSAccountEndpoint {
    try CTOSAccountEndpoint(url: #require(URL(string: text)))
}
private func onlineResponse(username: String, displayName: String? = nil, accessExpiry: Date? = nil, rotated: Bool = false) -> HomeAuthResponse {
    HomeAuthResponse(user: HomeUser(id: "online-fixture-" + username, username: username, displayName: displayName ?? username.capitalized, role: .member, scopes: ["browser:session"]),
        session: HomeSessionCredentials(id: "online-session-" + username,
            accessToken: "ctos_a_" + String(repeating: username == "bob" ? "B" : rotated ? "R" : "A", count: 43),
            accessExpiresAt: accessExpiry ?? Date().addingTimeInterval(600),
            refreshToken: "ctos_r_" + String(repeating: username == "bob" ? "D" : rotated ? "T" : "C", count: 43),
            refreshExpiresAt: Date().addingTimeInterval(30 * 86_400)))
}
@MainActor private struct OnlineAccountFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-online-tests-" + UUID().uuidString)
    let keys = MemoryVaultKeyStore()
    let vault: EncryptedVault
    let endpoint: CTOSAccountEndpoint
    let store: CTOSAccountStore
    init(api: OnlineAPIFixture) throws {
        endpoint = try onlineEndpoint()
        vault = EncryptedVault(directory: directory, keyStore: keys)
        store = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in api })
    }
    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}
private actor OnlineAPIFixture: CTOSAccountAPI {
    var loginCount = 0, registerCount = 0, refreshCount = 0, meCount = 0
    private var meError: CTOSAccountError?, refreshError: CTOSAccountError?, logoutError: CTOSAccountError?, registerError: CTOSAccountError?
    private var meResponse: HomeSessionInfo?, refreshResponse: HomeAuthResponse?
    private var usersByToken: [String: HomeAuthResponse] = [:]
    private var revoked: [String] = []
    private var holdLogin = false
    private var held: (HomeAuthResponse, CheckedContinuation<HomeAuthResponse, Never>)?
    var hasHeldLogin: Bool { held != nil }
    func setMeError(_ error: CTOSAccountError?) { meError = error }
    func setRefreshError(_ error: CTOSAccountError?) { refreshError = error }
    func setLogoutError(_ error: CTOSAccountError?) { logoutError = error }
    func setRegisterError(_ error: CTOSAccountError?) { registerError = error }
    func setMeResponse(_ value: HomeSessionInfo) { meResponse = value }
    func setRefreshResponse(_ value: HomeAuthResponse) { refreshResponse = value }
    func wasRevoked(_ token: String) -> Bool { revoked.contains(token) }
    func holdNextLogin() { holdLogin = true }
    func releaseHeldLogin() { if let pending = held { held = nil; pending.1.resume(returning: pending.0) } }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        loginCount += 1
        let response = onlineResponse(username: username); usersByToken[response.session.accessToken] = response
        if holdLogin { holdLogin = false; return await withCheckedContinuation { held = (response, $0) } }
        return response
    }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse {
        registerCount += 1
        if let registerError { throw registerError }
        let response = onlineResponse(username: username, displayName: displayName); usersByToken[response.session.accessToken] = response
        return response
    }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        meCount += 1
        if let meError { throw meError }
        if let meResponse { return meResponse }
        let response = usersByToken[accessToken] ?? onlineResponse(username: "alice")
        return HomeSessionInfo(user: response.user, session: .init(id: response.session.id, accessExpiresAt: response.session.accessExpiresAt, refreshExpiresAt: response.session.refreshExpiresAt))
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse {
        refreshCount += 1
        if let refreshError { throw refreshError }
        return refreshResponse ?? onlineResponse(username: "alice", rotated: true)
    }
    func logout(refreshToken: String) async throws {
        try Task.checkCancellation()
        if let logoutError { throw logoutError }
        revoked.append(refreshToken)
    }
}

private final class OnlineHTTPFixture: URLProtocol, @unchecked Sendable {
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
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let reply: Reply? = Self.lock.withLock {
            Self.captured.append(Captured(request: request, body: body))
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        guard let reply else { client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return }
        var headers = reply.headers; headers["Content-Type"] = "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
