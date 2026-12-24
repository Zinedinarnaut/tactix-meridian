import Foundation
import Testing
@testable import Atlas

@Suite("Account profile appearance sync", .serialized)
@MainActor struct ProfileMediaSyncTests {
    @Test func existingMacAppearanceReachesPhoneWithoutEchoingOrCrossingAccounts() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        let other = try await MediaClientFixture(server: server, username: "bob")
        defer { mac.cleanup(); phone.cleanup(); other.cleanup() }
        #expect(!phone.store.canEditAppearance(for: phone.account.user?.id))
        mac.library.values = [.avatar: Data("animated-original-bytes".utf8), .banner: Data("cover-original-bytes".utf8),
                              .decoration: try AvatarDecorationSelection(id: "pink_headset").encoded()]
        await mac.store.syncNow(); await phone.store.syncNow(); await other.store.syncNow()
        #expect(phone.library.values == mac.library.values)
        #expect(phone.store.canEditAppearance(for: phone.account.user?.id))
        #expect(other.library.values.isEmpty)
        #expect(await server.commits == 3)
        await phone.store.syncNow(); await mac.store.syncNow()
        #expect(await server.commits == 3)
        #expect(mac.store.message == nil && phone.store.lastSynced != nil)
        let ciphertext = try Data(contentsOf: mac.vault.directory.appendingPathComponent(mac.stateKey + ".ctvault"))
        #expect(ciphertext.range(of: Data("animated-original-bytes".utf8)) == nil)
    }

    @Test func lostAcknowledgementReplaysExactMutationAfterRestartWithoutErasingNewerLocalEdit() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.avatar] = Data("first".utf8)
        await mac.store.syncNow(); await phone.store.syncNow()
        mac.library.values[.avatar] = Data("second".utf8)
        await server.dropNextReply()
        await mac.store.syncNow()
        let pending = try #require(try mac.vault.read(ProfileMediaLocalState.self, key: mac.stateKey)?.assets["avatar"]?.pending)
        mac.library.values[.avatar] = Data("third".utf8)
        mac.store = mac.makeStore()
        await mac.store.syncNow(); await phone.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("third".utf8))
        let uses = await server.mutationIDs.filter { $0 == pending.mutationId }
        #expect(uses.count == 2)
        #expect(await server.commits == 3)
        #expect(try mac.vault.read(ProfileMediaLocalState.self, key: mac.stateKey)?.assets["avatar"]?.pending == nil)
    }

    @Test func remoteDeletionAndFirstJoinTombstoneCannotResurrectAnOldCachedCover() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.banner] = Data("old cover".utf8)
        await mac.store.syncNow(); await phone.store.syncNow()
        phone.library.values[.banner] = nil
        await phone.store.syncNow(); await mac.store.syncNow()
        #expect(mac.library.values[.banner] == nil)
        let stale = try await MediaClientFixture(server: server)
        defer { stale.cleanup() }
        stale.library.values[.banner] = Data("old cover".utf8)
        await stale.store.syncNow(); await stale.store.syncNow()
        #expect(stale.library.values[.banner] == nil)
        #expect(await server.commits == 2)
    }

    @Test func openChooserRefusalDoesNotTurnOldLocalPictureIntoAnUpload() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.avatar] = Data("old".utf8)
        await mac.store.syncNow(); await phone.store.syncNow()
        mac.library.values[.avatar] = Data("new".utf8)
        await mac.store.syncNow()
        phone.library.refuseApply = true
        await phone.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("old".utf8))
        #expect(await server.commits == 2)
        phone.library.refuseApply = false
        await phone.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("new".utf8))
        #expect(await server.commits == 2)
    }

    @Test func firstFetchPreservesAnEditMadeWhileItsResponseWasInFlight() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.avatar] = Data("remote".utf8); await mac.store.syncNow()
        await server.holdNextFetch()
        let task = Task { await phone.store.syncNow() }
        try await waitForHeld(server)
        phone.library.values[.avatar] = Data("chosen on phone".utf8)
        await server.release(); await task.value
        await mac.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("chosen on phone".utf8))
        #expect(mac.library.values[.avatar] == Data("chosen on phone".utf8))
    }

    @Test func explicitOfflineChangesRebaseAgainstConcurrentEdits() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.banner] = Data("original".utf8)
        await mac.store.syncNow(); await phone.store.syncNow()
        mac.library.values[.banner] = Data("Mac edit".utf8); await mac.store.syncNow()
        phone.library.values[.banner] = Data("phone edit".utf8); await phone.store.syncNow()
        await mac.store.syncNow()
        #expect(mac.library.values[.banner] == Data("phone edit".utf8))
        #expect(await server.commits == 3)
    }

    @Test func accountChangeWhileFetchingDoesNotApplyPreviousAccountsPicture() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.avatar] = Data("Alice only".utf8); await mac.store.syncNow()
        await server.holdNextFetch()
        let task = Task { await phone.store.syncNow() }
        try await waitForHeld(server)
        await phone.account.signOut(); await phone.account.signIn(username: "bob", password: "Synthetic fixture only")
        phone.store.accountChanged()
        await server.release(); await task.value
        #expect(phone.library.values.isEmpty)
        await phone.store.syncNow()
        #expect(phone.library.values.isEmpty)
    }

    @Test func failedIncomingCheckpointCannotReuploadAnOlderRemotePictureAfterRestart() async throws {
        let server = MediaServerFixture()
        let mac = try await MediaClientFixture(server: server), phone = try await MediaClientFixture(server: server)
        defer { mac.cleanup(); phone.cleanup() }
        mac.library.values[.avatar] = Data("A".utf8)
        await mac.store.syncNow(); await phone.store.syncNow()
        mac.library.values[.avatar] = Data("B".utf8); await mac.store.syncNow()
        phone.library.afterApply = { phone.files.rejectStateWrites = true }
        await phone.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("B".utf8))
        #expect(try phone.vault.read(ProfileMediaLocalState.self, key: phone.stateKey)?.assets["avatar"]?.incoming != nil)
        mac.library.values[.avatar] = Data("C".utf8); await mac.store.syncNow()
        phone.library.afterApply = nil; phone.files.rejectStateWrites = false
        try await phone.vault.unlock()
        phone.store = phone.makeStore()
        await phone.store.syncNow()
        #expect(phone.library.values[.avatar] == Data("C".utf8))
        #expect(await server.commits == 3)
        #expect(try phone.vault.read(ProfileMediaLocalState.self, key: phone.stateKey)?.assets["avatar"]?.incoming == nil)
    }

    @Test func cachedAccountAppearanceRemainsEditableDuringAnOfflineLaunch() async throws {
        let server = MediaServerFixture()
        let client = try await MediaClientFixture(server: server)
        defer { client.cleanup() }
        client.library.values[.avatar] = Data("original".utf8); await client.store.syncNow()
        await client.authStatus.setOffline(true); await client.account.refresh()
        #expect(client.account.state == .offline)
        client.store = client.makeStore(); client.store.accountChanged()
        #expect(client.store.canEditAppearance(for: client.account.user?.id))
        client.library.values[.avatar] = Data("offline edit".utf8); await client.store.syncNow()
        #expect(await server.commits == 1)
        await client.authStatus.setOffline(false); await client.account.refresh(); await client.store.syncNow()
        #expect(await server.commits == 2)
    }

    private func waitForHeld(_ server: MediaServerFixture) async throws {
        for _ in 0..<500 {
            if await server.isHeld { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw ProfileMediaError.unavailable
    }
}

@MainActor private final class MediaMemoryLibrary: ProfileMediaLibrary {
    var values: [ProfileMediaKind: Data] = [:]
    var refuseApply = false
    var afterApply: (() -> Void)?
    func readMedia(_ kind: ProfileMediaKind, userID: String) throws -> Data? { values[kind] }
    func applyMedia(_ data: Data?, kind: ProfileMediaKind, userID: String, ifCurrent expected: Data?) async throws -> Bool {
        guard !refuseApply, values[kind] == expected else { return false }
        values[kind] = data; afterApply?(); return true
    }
}

@MainActor private final class MediaClientFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-media-test-" + UUID().uuidString)
    let vault: EncryptedVault
    let files = MediaFaultFiles()
    let account: CTOSAccountStore
    let library = MediaMemoryLibrary()
    let server: MediaServerFixture
    let authStatus = MediaAuthStatus()
    let endpoint = try! CTOSAccountEndpoint(url: URL(string: "https://media.fixture.test")!)
    var store: ProfileMediaSyncStore!
    var stateKey: String { ProfileMediaSyncStore.recordKey(origin: endpoint.origin, userID: account.user!.id) }
    init(server: MediaServerFixture, username: String = "alice") async throws {
        self.server = server
        vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore(), files: files)
        let status = authStatus
        account = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in MediaAuthFixture(status: status) })
        await account.signIn(username: username, password: "Synthetic fixture only")
        _ = try #require(account.user)
        store = makeStore()
    }
    func makeStore() -> ProfileMediaSyncStore { ProfileMediaSyncStore(account: account, vault: vault, library: library, api: server) }
    func cleanup() { store.stop(); try? FileManager.default.removeItem(at: directory) }
}

private final class MediaFaultFiles: VaultFileAccess {
    var rejectStateWrites = false
    private let files = SecureVaultFiles()
    func exists(_ url: URL) -> Bool { files.exists(url) }
    func prepareDirectory(_ url: URL) throws { try files.prepareDirectory(url) }
    func read(_ url: URL) throws -> Data { try files.read(url) }
    func writeAtomically(_ data: Data, to url: URL) throws {
        if rejectStateWrites && url.lastPathComponent.hasPrefix("atlas-profile-media-sync-") { throw VaultError.fileAccess }
        try files.writeAtomically(data, to: url)
    }
    func remove(_ url: URL) throws { try files.remove(url) }
    func hasEncryptedRecords(in directory: URL) throws -> Bool { try files.hasEncryptedRecords(in: directory) }
}

private actor MediaAuthStatus {
    var offline = false
    func setOffline(_ value: Bool) { offline = value }
}
private struct MediaAuthFixture: CTOSAccountAPI {
    let status: MediaAuthStatus
    static func response(_ username: String) -> HomeAuthResponse {
        let letter = username == "alice" ? "a" : "b"
        return .init(user: .init(id: "media-fixture-" + username, username: username, displayName: username, role: .member, scopes: ["browser:session"]),
                     session: .init(id: "session-" + username, accessToken: String(repeating: letter, count: 64), accessExpiresAt: Date().addingTimeInterval(3600), refreshToken: String(repeating: letter.uppercased(), count: 64), refreshExpiresAt: Date().addingTimeInterval(86400)))
    }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse { Self.response(username) }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse { Self.response(username) }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        if await status.offline { throw URLError(.notConnectedToInternet) }
        let r = Self.response(accessToken.first == "a" ? "alice" : "bob")
        return .init(user: r.user, session: .init(id: r.session.id, accessExpiresAt: r.session.accessExpiresAt, refreshExpiresAt: r.session.refreshExpiresAt))
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse { throw CTOSAccountError.refreshUnconfirmed }
    func logout(refreshToken: String) async throws {}
}

private actor MediaServerFixture: ProfileMediaAPI {
    private var records: [String: ProfileMediaRecord] = [:]
    private var receipts: [UUID: ProfileMediaRecord] = [:]
    private(set) var commits = 0
    private(set) var mutationIDs: [UUID] = []
    private var loseReply = false, holdFetch = false
    private var held: CheckedContinuation<Void, Never>?
    var isHeld: Bool { held != nil }
    func dropNextReply() { loseReply = true }
    func holdNextFetch() { holdFetch = true }
    func release() { held?.resume(); held = nil }
    private func key(_ kind: ProfileMediaKind, _ token: String) -> String { String(token.prefix(1)) + "/" + kind.rawValue }
    func fetch(_ kind: ProfileMediaKind, revision: Int64?, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaRecord? {
        let r = records[key(kind, accessToken)] ?? .init(kind: kind, revision: 0, deleted: true)
        if holdFetch { holdFetch = false; await withCheckedContinuation { held = $0 } }
        return revision == r.revision ? nil : r
    }
    func put(_ mutation: ProfileMediaMutation, kind: ProfileMediaKind, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaPutResult {
        mutationIDs.append(mutation.mutationId)
        if let r = receipts[mutation.mutationId] { return .init(accepted: true, record: r) }
        let k = key(kind, accessToken)
        let old = records[k] ?? .init(kind: kind, revision: 0, deleted: true)
        guard mutation.baseRevision == old.revision else { return .init(accepted: false, record: old) }
        let r = ProfileMediaRecord(kind: kind, revision: old.revision + 1, deleted: mutation.deleted, dataBase64: mutation.dataBase64,
                                   updatedAt: "2026-11-15T00:00:00.000Z", mutationId: mutation.mutationId)
        records[k] = r; receipts[mutation.mutationId] = r; commits += 1
        if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
        return .init(accepted: true, record: r)
    }
}
