import Foundation
import Testing
@testable import Atlas

@Suite("Account browser sync safety", .serialized)
@MainActor struct BrowserSyncTests {
    @Test func goldenBackendJSONDecodesAndRequestRoundTrips() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Tests/AtlasTests/Fixtures/browser_sync_contract.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let requestData = try JSONSerialization.data(withJSONObject: #require(fixture["request"]))
        let responseData = try JSONSerialization.data(withJSONObject: #require(fixture["response"]))
        let request = try JSONDecoder().decode(BrowserSyncRequest.self, from: requestData)
        let response = try JSONDecoder().decode(BrowserSyncResponse.self, from: responseData)
        #expect(request.device.platform == "macOS" && request.mutations[0].kind == .bookmark)
        #expect(response.changes[0].deviceId == request.device.id && response.cursor == 1)
        #expect(BrowserSyncWire.date(response.changes[0].updatedAt) != nil)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
        #expect(encoded == (try #require(fixture["request"] as? NSDictionary)))
    }

    @Test func plannerDistinguishesExplicitDeletesCapacityEvictionAndRemoteTabs() {
        let device = UUID(), remoteDevice = UUID()
        let bookmark = syncPayload("Saved", "https://example.com/bookmark")
        let history = syncPayload("Visited", "https://example.com/history")
        let bookmarkRecord = syncRecord(.bookmark, bookmark, revision: 3, device: device)
        let historyRecord = syncRecord(.history, history, revision: 4, device: device)
        let remoteTab = syncRecord(.tab, syncPayload("Remote", "https://example.com/tab"), revision: 5, device: remoteDevice)
        var state = BrowserSyncLocalState(userID: "fixture-alice", deviceID: device)
        state.records = [bookmarkRecord.key: bookmarkRecord, historyRecord.key: historyRecord, remoteTab.key: remoteTab]
        state.observed = [bookmarkRecord.key: bookmark, historyRecord.key: history]
        var snapshot = BrowserSyncSnapshot()
        // Absence, including local capacity eviction, is never a bookmark/history delete.
        #expect(BrowserSyncStore.mutations(snapshot, state: state).isEmpty)
        snapshot.deletedKeys = [bookmarkRecord.key, historyRecord.key]
        let deletions = BrowserSyncStore.mutations(snapshot, state: state)
        #expect(deletions.count == 2 && deletions.allSatisfy(\.deleted))
        #expect(!deletions.contains { $0.id == remoteTab.id })
        var empty = BrowserSyncLocalState(userID: "fixture-alice", deviceID: device)
        empty.observed = [:]
        let unknownDelete = BrowserSyncStore.mutations(snapshot, state: empty)
        #expect(unknownDelete.count == 2 && unknownDelete.allSatisfy { $0.baseRevision == 0 && $0.deleted })
    }

    @Test func twoClientsShareBookmarksAndListRemoteTabsWithoutOpeningThem() async throws {
        let server = SyncServerFixture()
        let mac = try await SyncClientFixture(server: server, username: "alice")
        let phone = try await SyncClientFixture(server: server, username: "alice")
        defer { mac.cleanUp(); phone.cleanUp() }
        mac.library.add(.bookmark, syncPayload("Saved on Mac", "https://example.com/saved"))
        let tabID = UUID(); mac.library.add(.tab, syncPayload("Mac tab", "https://example.com/tab"), id: tabID)
        await mac.store.syncNow(); await phone.store.syncNow()
        #expect(phone.library.snapshot.values.values.contains { $0.title == "Saved on Mac" })
        #expect(phone.store.remoteTabs.count == 1 && phone.store.remoteTabs[0].id == tabID)
        #expect(!phone.library.snapshot.kinds.values.contains(.tab))
        #expect(mac.store.remoteTabs.isEmpty)
        let requests = await server.requests(for: "alice")
        #expect(!requests.flatMap(\.mutations).contains { $0.id == tabID && $0.deleted })
    }

    @Test func unavailableLibraryDuringAccountRestoreCannotSendTabDeletions() async throws {
        let server = SyncServerFixture()
        let client = try await SyncClientFixture(server: server, username: "alice")
        defer { client.cleanUp() }
        let tabID = UUID()
        client.library.add(.tab, syncPayload("Keep", "https://example.com/keep"), id: tabID)
        await client.store.syncNow()
        let before = try Data(contentsOf: client.vault.recordURL(for: client.stateKey))
        let count = await server.requests(for: "alice").count

        // Reopen the saved account. While the network verifies it, the
        // library becomes unreadable and would report an empty tab list.
        let service = SyncAccountFixture(beforeVerification: { client.library.storageAvailable = false })
        let account = CTOSAccountStore(endpoint: client.endpoint, vault: client.vault, apiFactory: { _ in service })
        let reopened = BrowserSyncStore(account: account, vault: client.vault, library: client.library,
                                        api: server, defaults: client.defaults)
        await reopened.syncNow()
        #expect(!client.library.storageAvailable && account.isAuthenticated)
        #expect(await server.requests(for: "alice").count == count)
        #expect(try Data(contentsOf: client.vault.recordURL(for: client.stateKey)) == before)

        client.library.storageAvailable = true
        await reopened.syncNow()
        #expect(reopened.lastSynced != nil)
        #expect((await server.records(for: "alice")).contains { $0.id == tabID && !$0.deleted })
        #expect(!(await server.requests(for: "alice")).flatMap(\.mutations).contains { $0.id == tabID && $0.deleted })
    }

    @Test func unavailableLibraryDuringExchangePreservesPendingAcknowledgement() async throws {
        let server = SyncServerFixture()
        let client = try await SyncClientFixture(server: server, username: "alice")
        defer { client.cleanUp() }
        let tabID = UUID()
        client.library.add(.tab, syncPayload("Keep", "https://example.com/keep"), id: tabID)
        await server.holdNextResponse()
        let sending = Task { await client.store.syncNow() }
        for _ in 0..<1_000 {
            if await server.isWaiting { break }
            await Task.yield()
        }
        try #require(await server.isWaiting)
        client.library.storageAvailable = false
        await server.releaseResponse()
        await sending.value
        let state = try #require(try client.vault.read(BrowserSyncLocalState.self, key: client.stateKey))
        #expect(state.pending?.request.mutations.first?.id == tabID)
        #expect(state.cursor == 0 && state.lastSynced == nil)
        client.library.storageAvailable = true
        await client.store.syncNow()
        let recovered = try #require(try client.vault.read(BrowserSyncLocalState.self, key: client.stateKey))
        #expect(recovered.pending == nil && recovered.cursor == 1)
        #expect((await server.records(for: "alice")).contains { $0.id == tabID && !$0.deleted })
    }

    @Test func windowsDeviceSyncsSavedSitesAndListsRemoteTabsWithoutOpeningThem() async throws {
        let server = SyncServerFixture()
        let mac = try await SyncClientFixture(server: server, username: "alice")
        defer { mac.cleanUp() }
        let windowsID = UUID(), tabID = UUID()
        let saved = syncPayload("Saved on Windows", "https://example.com/windows-saved")
        let request = BrowserSyncRequest(device: .init(id: windowsID, name: "Atlas on Windows", platform: "Windows"), cursor: 0, mutations: [
            .init(id: BrowserSyncWire.siteID(.bookmark, url: saved.url), kind: .bookmark, baseRevision: 0, deleted: false, payload: saved),
            .init(id: tabID, kind: .tab, baseRevision: 0, deleted: false, payload: syncPayload("Windows tab", "https://example.com/windows-tab"))
        ])
        _ = try await server.exchange(request, endpoint: mac.endpoint, accessToken: SyncAccountFixture.response("alice").session.accessToken)
        await mac.store.syncNow()
        #expect(mac.store.message == nil)
        #expect(mac.library.snapshot.values.values.contains { $0.title == "Saved on Windows" })
        let remote = try #require(mac.store.remoteTabs.first)
        #expect(mac.store.remoteTabs.count == 1 && remote.id == tabID && remote.deviceName == "Atlas on Windows")
        #expect(!mac.library.snapshot.kinds.values.contains(.tab))
        let state = try #require(try mac.vault.read(BrowserSyncLocalState.self, key: mac.stateKey))
        #expect(state.devices.contains { $0.id == windowsID && $0.platform == "Windows" })
        // A later Mac write must not turn a remote Windows tab into a local tab
        // or delete the remote device's open tab.
        mac.library.add(.bookmark, syncPayload("Saved on Mac", "https://example.com/mac-after-windows"))
        await mac.store.syncNow()
        let macRequests = await server.requests(for: "alice").filter { $0.device.id != windowsID }
        #expect(!macRequests.flatMap(\.mutations).contains { $0.kind == .tab })
        #expect((await server.records(for: "alice")).contains { $0.id == tabID && !$0.deleted && $0.deviceId == windowsID })
    }

    @Test func unsupportedRemotePlatformCannotApplySavedSitesOrTabs() async throws {
        let server = SyncServerFixture()
        let mac = try await SyncClientFixture(server: server, username: "alice")
        defer { mac.cleanUp() }
        let payload = syncPayload("Unaccepted remote data", "https://example.com/unsupported-device")
        let request = BrowserSyncRequest(device: .init(id: UUID(), name: "Unknown device", platform: "UnknownOS"), cursor: 0, mutations: [
            .init(id: BrowserSyncWire.siteID(.bookmark, url: payload.url), kind: .bookmark, baseRevision: 0, deleted: false, payload: payload)
        ])
        _ = try await server.exchange(request, endpoint: mac.endpoint, accessToken: SyncAccountFixture.response("alice").session.accessToken)
        await mac.store.syncNow()
        #expect(mac.store.message == BrowserSyncError.invalidResponse.localizedDescription)
        #expect(mac.library.snapshot.values.isEmpty && mac.store.remoteTabs.isEmpty)
        let state = try #require(try mac.vault.read(BrowserSyncLocalState.self, key: mac.stateKey))
        #expect(state.cursor == 0 && state.records.isEmpty)
    }

    @Test func offlineDeletionAndLostAcknowledgementSurviveRestartWithoutResurrection() async throws {
        let server = SyncServerFixture()
        let first = try await SyncClientFixture(server: server, username: "alice")
        let second = try await SyncClientFixture(server: server, username: "alice")
        defer { first.cleanUp(); second.cleanUp() }
        let payload = syncPayload("Delete offline", "https://example.com/offline")
        first.library.add(.bookmark, payload)
        await first.store.syncNow(); await second.store.syncNow()
        first.library.remove(.bookmark, url: payload.url)
        await server.setOffline(true)
        await first.store.syncNow()
        let pending = try #require(try first.vault.read(BrowserSyncLocalState.self, key: first.stateKey)?.pending)
        #expect(pending.request.mutations.count == 1 && pending.request.mutations[0].deleted)
        await server.setOffline(false); await server.dropNextCommittedResponse()
        let restarted = first.makeStore()
        await restarted.syncNow()
        let deletedRevision = await server.revision(for: "alice")
        #expect(try first.vault.read(BrowserSyncLocalState.self, key: first.stateKey)?.pending != nil)
        await restarted.syncNow(); await second.store.syncNow()
        #expect(await server.revision(for: "alice") == deletedRevision)
        #expect(!second.library.snapshot.values.values.contains { $0.url == payload.url })
        #expect((await server.records(for: "alice")).allSatisfy(\.deleted))
        #expect(try first.vault.read(BrowserSyncLocalState.self, key: first.stateKey)?.pending == nil)
    }

    @Test func deleteWhileRequestIsInFlightIsQueuedAgainstAcknowledgedRevision() async throws {
        let server = SyncServerFixture()
        let client = try await SyncClientFixture(server: server, username: "alice")
        defer { client.cleanUp() }
        let payload = syncPayload("Concurrent delete", "https://example.com/inflight")
        client.library.add(.bookmark, payload)
        await server.holdNextResponse()
        let sending = Task { await client.store.syncNow() }
        while !(await server.isWaiting) { await Task.yield() }
        client.library.remove(.bookmark, url: payload.url)
        await server.releaseResponse(); await sending.value
        let records = await server.records(for: "alice")
        #expect(records.count == 1 && records[0].deleted && records[0].revision == 2)
        #expect(client.library.snapshot.values.isEmpty)
    }

    @Test func staleOfflineEditCannotResurrectAnAuthoritativeTombstone() async throws {
        let server = SyncServerFixture()
        let first = try await SyncClientFixture(server: server, username: "alice")
        let second = try await SyncClientFixture(server: server, username: "alice")
        defer { first.cleanUp(); second.cleanUp() }
        let original = syncPayload("Original", "https://example.com/stale")
        first.library.add(.bookmark, original)
        await first.store.syncNow(); await second.store.syncNow()
        second.library.add(.bookmark, syncPayload("Offline stale edit", original.url))
        await server.setOffline(true); await second.store.syncNow(); await server.setOffline(false)
        first.library.remove(.bookmark, url: original.url); await first.store.syncNow()
        await second.store.syncNow()
        #expect(second.library.snapshot.values.isEmpty)
        #expect((await server.records(for: "alice")).allSatisfy(\.deleted))
    }

    @Test func distinctHistoryVisitsToSameURLSurviveAcrossClients() async throws {
        let server = SyncServerFixture()
        let first = try await SyncClientFixture(server: server, username: "alice")
        let second = try await SyncClientFixture(server: server, username: "alice")
        defer { first.cleanUp(); second.cleanUp() }
        var old = syncPayload("Old visit", "https://example.com/history")
        old.visitedAt = "2026-01-01T00:00:00Z"
        let oldID = UUID(), newID = UUID()
        first.library.add(.history, old, id: oldID); await first.store.syncNow()
        var recent = old; recent.title = "New visit"; recent.visitedAt = "2026-11-15T00:00:00Z"
        second.library.add(.history, recent, id: newID); await second.store.syncNow(); await first.store.syncNow()
        #expect(first.library.snapshot.values.count == 2 && second.library.snapshot.values.count == 2)
        #expect(Set((await server.records(for: "alice")).map(\.id)) == [oldID, newID])
        #expect(Set(first.library.snapshot.values.values.compactMap(\.visitedAt)) == [old.visitedAt!, recent.visitedAt!])
        // An explicit history deletion affects one visit, not every URL match.
        first.library.remove(.history, id: oldID)
        await first.store.syncNow(); await second.store.syncNow()
        #expect(second.library.snapshot.values.count == 1)
        #expect(second.library.snapshot.ids.values.contains(newID))
    }

    @Test func anotherAccountCannotUploadTheExistingPersonalProfile() async throws {
        let server = SyncServerFixture()
        let client = try await SyncClientFixture(server: server, username: "alice")
        defer { client.cleanUp() }
        client.library.add(.bookmark, syncPayload("Alice private saved site", "https://example.com/alice"))
        await client.store.syncNow()
        await client.account.signOut(); await client.account.signIn(username: "bob", password: "Synthetic password 74!")
        client.store.accountChanged(); await client.store.syncNow()
        #expect(client.store.message?.contains("different account") == true)
        #expect((await server.requests(for: "bob")).isEmpty)
        #expect((await server.records(for: "bob")).isEmpty)
        #expect(client.store.remoteTabs.isEmpty)
    }

    @Test func equalRevisionFeedEchoCannotEraseEditOmittedByThePacketLimit() async throws {
        let unused = SyncServerFixture()
        let client = try await SyncClientFixture(server: unused, username: "alice")
        defer { client.cleanUp() }
        let device = UUID()
        let old = syncPayload("Previously acknowledged", "https://example.com/paged-unsent-0")
        let cached = syncRecord(.bookmark, old, revision: 600, device: device)
        var state = BrowserSyncLocalState(userID: "sync-fixture-alice", deviceID: device)
        state.cursor = 500; state.records[cached.key] = cached; state.observed[cached.key] = old
        try client.vault.write(device, key: "atlas-sync-device-id")
        try client.vault.write(state, key: client.stateKey)
        client.library.add(.bookmark, syncPayload("Unsent local edit", old.url))
        var index = 0, added = 0
        while added < 200 {
            let payload = syncPayload("Other edit", "https://example.com/earlier-\(index)")
            let key = BrowserSyncWire.key(.bookmark, BrowserSyncWire.siteID(.bookmark, url: payload.url))
            if key < cached.key { client.library.add(.bookmark, payload); added += 1 }
            index += 1
        }
        let api = SyncEchoFixture(cached: cached)
        let sync = BrowserSyncStore(account: client.account, vault: client.vault, library: client.library, api: api, defaults: client.defaults)
        await sync.syncNow()
        #expect(await api.firstRequestOmittedCachedRecord)
        #expect(client.library.snapshot.values[cached.key]?.title == "Unsent local edit")
        #expect(await api.cachedTitle == "Unsent local edit")
    }

    #if canImport(ChromiumBridge)
    @Test func actualLibraryEnvelopePreservesDistinctVisitIDsAndDurableDeleteIntents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-sync-library-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = MemoryVaultKeyStore()
        // Use one injected memory key store for the actual library and reopen.
        let sharedVault = EncryptedVault(directory: directory.appendingPathComponent("shared-vault"), keyStore: keys)
        let library = LibraryStore(directory: directory.appendingPathComponent("legacy"), vault: sharedVault)
        let firstID = UUID(), secondID = UUID(), device = UUID()
        var first = syncRecord(.history, syncPayload("First visit", "https://example.com/revisited"), revision: 1, device: device)
        first.id = firstID; first.payload?.visitedAt = "2026-01-01T00:00:00Z"
        var second = first; second.id = secondID; second.revision = 2; second.payload?.title = "Second visit"; second.payload?.visitedAt = "2026-11-15T00:00:00Z"
        try library.applySyncedRecords([first, second])
        #expect(Set(library.history.map(\.id)) == [firstID, secondID])
        library.removeHistory(firstID)
        let reopened = LibraryStore(directory: directory.appendingPathComponent("legacy"), vault: EncryptedVault(directory: sharedVault.directory, keyStore: keys))
        #expect(reopened.history.map(\.id) == [secondID])
        let snapshot = MacBrowserSyncAdapter(library: reopened).syncSnapshot()
        #expect(snapshot.ids.values.contains(secondID))
        #expect(snapshot.deletedKeys.contains(BrowserSyncWire.key(.history, firstID)))
    }

    @Test func atomicSitesWriteFailureCannotSplitHistoryFromItsDeletionIntents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-sync-atomic-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = MemoryVaultKeyStore(), files = SyncFaultFiles()
        let vault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys, files: files)
        let library = LibraryStore(directory: directory.appendingPathComponent("legacy"), vault: vault)
        let device = UUID()
        try library.applySyncedRecords([syncRecord(.history, syncPayload("Visit one", "https://example.com/one"), revision: 1, device: device), syncRecord(.history, syncPayload("Visit two", "https://example.com/two"), revision: 2, device: device)])
        let url = try vault.recordURL(for: "library-sites-v1"), before = try Data(contentsOf: vault.recordURL(for: "library-sites-v1"))
        files.rejectSites = true; library.clearHistory()
        #expect(library.history.count == 2 && library.syncDeletionIntents.isEmpty)
        #expect(try Data(contentsOf: url) == before)
        let reopened = LibraryStore(directory: directory.appendingPathComponent("legacy"), vault: EncryptedVault(directory: vault.directory, keyStore: keys))
        #expect(reopened.history.count == 2 && reopened.syncDeletionIntents.isEmpty)
        files.rejectSites = false
        let usable = LibraryStore(directory: directory.appendingPathComponent("legacy"), vault: vault)
        let writes = files.siteWrites; usable.clearHistory()
        #expect(files.siteWrites == writes + 1)
        let committed = try #require(try vault.read(LibrarySitesRecord.self, key: "library-sites-v1"))
        #expect(committed.history.isEmpty && committed.deletions.count == 2)
    }
    #endif
}

private func syncPayload(_ title: String, _ url: String) -> BrowserSyncPayload { .init(title: title, url: url) }
private func syncRecord(_ kind: BrowserSyncKind, _ payload: BrowserSyncPayload, revision: Int64, device: UUID) -> BrowserSyncRecord {
    .init(id: BrowserSyncWire.siteID(kind, url: payload.url), kind: kind, deviceId: device, revision: revision, deleted: false, payload: payload, updatedAt: "2026-11-15T00:00:00.000Z")
}
@MainActor private final class SyncLibraryFixture: BrowserSyncLibrary {
    var storageAvailable = true
    var snapshot = BrowserSyncSnapshot()
    func syncSnapshot() -> BrowserSyncSnapshot { storageAvailable ? snapshot : BrowserSyncSnapshot() }
    func add(_ kind: BrowserSyncKind, _ payload: BrowserSyncPayload, id: UUID? = nil) {
        let id = id ?? BrowserSyncWire.siteID(kind, url: payload.url)
        snapshot.deletedKeys.remove(BrowserSyncWire.key(kind, id))
        snapshot.add(kind, payload: payload, id: id)
    }
    func remove(_ kind: BrowserSyncKind, url: String) {
        let id = BrowserSyncWire.siteID(kind, url: url), key = BrowserSyncWire.key(kind, BrowserSyncWire.siteID(kind, url: url))
        snapshot.values.removeValue(forKey: key); snapshot.kinds[key] = kind; snapshot.ids[key] = id; snapshot.deletedKeys.insert(key)
    }
    func remove(_ kind: BrowserSyncKind, id: UUID) {
        let key = BrowserSyncWire.key(kind, id)
        snapshot.values.removeValue(forKey: key); snapshot.kinds[key] = kind; snapshot.ids[key] = id; snapshot.deletedKeys.insert(key)
    }
    func applySync(_ records: [BrowserSyncRecord]) throws {
        for record in records where record.kind != .tab {
            if record.deleted { snapshot.values.removeValue(forKey: record.key); snapshot.kinds.removeValue(forKey: record.key); snapshot.ids.removeValue(forKey: record.key); snapshot.deletedKeys.remove(record.key) }
            else if let payload = record.payload { snapshot.add(record.kind, payload: payload, id: record.id) }
        }
    }
}

private struct SyncAccountFixture: CTOSAccountAPI {
    var beforeVerification: (@MainActor @Sendable () -> Void)?
    static func response(_ username: String) -> HomeAuthResponse {
        let letter = username == "alice" ? "a" : "b"
        return .init(user: .init(id: "sync-fixture-" + username, username: username, displayName: username.capitalized, role: .member, scopes: ["browser:session"]),
            session: .init(id: "session-" + username, accessToken: String(repeating: letter, count: 64), accessExpiresAt: Date().addingTimeInterval(3600), refreshToken: String(repeating: letter.uppercased(), count: 64), refreshExpiresAt: Date().addingTimeInterval(86400)))
    }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse { Self.response(username) }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse { Self.response(username) }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        await beforeVerification?()
        let response = Self.response(accessToken.first == "a" ? "alice" : "bob")
        return .init(user: response.user, session: .init(id: response.session.id, accessExpiresAt: response.session.accessExpiresAt, refreshExpiresAt: response.session.refreshExpiresAt))
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse { throw CTOSAccountError.refreshUnconfirmed }
    func logout(refreshToken: String) async throws {}
}
@MainActor private final class SyncClientFixture {
    let directory: URL
    let suite: String
    let vault: EncryptedVault
    let defaults: UserDefaults
    let account: CTOSAccountStore
    let library = SyncLibraryFixture()
    let server: SyncServerFixture
    let endpoint: CTOSAccountEndpoint
    var store: BrowserSyncStore!
    var stateKey: String { BrowserSyncStore.recordKey(origin: endpoint.origin, userID: account.user?.id ?? "sync-fixture-alice") }
    init(server: SyncServerFixture, username: String) async throws {
        self.server = server
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-sync-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        vault = EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore())
        suite = "atlas-sync-test-" + UUID().uuidString; defaults = UserDefaults(suiteName: suite)!
        endpoint = try CTOSAccountEndpoint(url: URL(string: "https://accounts.sync.fixture.test")!)
        account = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in SyncAccountFixture() })
        await account.signIn(username: username, password: "Synthetic password 74!")
        store = makeStore()
    }
    func makeStore() -> BrowserSyncStore { BrowserSyncStore(account: account, vault: vault, library: library, api: server, defaults: defaults) }
    func cleanUp() { store.stop(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
}

private actor SyncServerFixture: BrowserSyncAPI {
    private struct State { var revision: Int64 = 0; var records: [String: BrowserSyncRecord] = [:]; var devices: [UUID: BrowserSyncDevice] = [:] }
    private var accounts: [String: State] = [:]
    private var seen: [String: [BrowserSyncRequest]] = [:]
    private var offline = false, dropCommitted = false, hold = false
    private var waiting: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { waiting != nil }
    func setOffline(_ value: Bool) { offline = value }
    func dropNextCommittedResponse() { dropCommitted = true }
    func holdNextResponse() { hold = true }
    func releaseResponse() { waiting?.resume(); waiting = nil }
    func requests(for user: String) -> [BrowserSyncRequest] { seen[user] ?? [] }
    func records(for user: String) -> [BrowserSyncRecord] { Array(accounts[user]?.records.values ?? Dictionary<String,BrowserSyncRecord>().values) }
    func revision(for user: String) -> Int64 { accounts[user]?.revision ?? 0 }
    func exchange(_ request: BrowserSyncRequest, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> BrowserSyncResponse {
        let user = accessToken.first == "a" ? "alice" : "bob"
        seen[user, default: []].append(request)
        if offline { throw URLError(.notConnectedToInternet) }
        var state = accounts[user] ?? State(); var acknowledgements: [BrowserSyncAcknowledgement] = []; var conflicts: [BrowserSyncConflict] = []
        var device = request.device; device.lastSeenAt = "2026-11-15T00:00:00.000Z"; state.devices[device.id] = device
        for mutation in request.mutations {
            let current = state.records[mutation.key]
            if let current, current.kind == .tab, current.deviceId != device.id { throw CTOSAccountError.forbidden }
            if let current, current.deleted == mutation.deleted, current.payload == mutation.payload { acknowledgements.append(.init(id: mutation.id, kind: mutation.kind, revision: current.revision)); continue }
            guard (current?.revision ?? 0) == mutation.baseRevision else { conflicts.append(.init(id: mutation.id, kind: mutation.kind, current: current)); continue }
            state.revision += 1
            state.records[mutation.key] = .init(id: mutation.id, kind: mutation.kind, deviceId: device.id, revision: state.revision, deleted: mutation.deleted, payload: mutation.payload, updatedAt: "2026-11-15T00:00:00.000Z")
            acknowledgements.append(.init(id: mutation.id, kind: mutation.kind, revision: state.revision))
        }
        accounts[user] = state
        let all = state.records.values.filter { $0.revision > request.cursor }.sorted { $0.revision < $1.revision }
        let changes = Array(all.prefix(500)), hasMore = all.count > 500
        let response = BrowserSyncResponse(version: 1, cursor: hasMore ? changes.last!.revision : state.revision, changes: changes, acknowledged: acknowledgements, conflicts: conflicts, devices: Array(state.devices.values), hasMore: hasMore)
        if hold { hold = false; await withCheckedContinuation { waiting = $0 } }
        if dropCommitted { dropCommitted = false; throw URLError(.networkConnectionLost) }
        return response
    }
}

/// Models a legitimate ACK beyond the feed cursor, followed by its old feed echo.
private actor SyncEchoFixture: BrowserSyncAPI {
    private var records: [String: BrowserSyncRecord]
    private var revision: Int64 = 600
    private let cachedKey: String
    private var calls = 0
    private(set) var firstRequestOmittedCachedRecord = false
    var cachedTitle: String? { records[cachedKey]?.payload?.title }
    init(cached: BrowserSyncRecord) { records = [cached.key: cached]; cachedKey = cached.key }
    func exchange(_ request: BrowserSyncRequest, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> BrowserSyncResponse {
        calls += 1
        if calls == 1 { firstRequestOmittedCachedRecord = !request.mutations.contains { $0.key == cachedKey } }
        var acknowledged: [BrowserSyncAcknowledgement] = []
        for mutation in request.mutations {
            guard mutation.baseRevision == (records[mutation.key]?.revision ?? 0) else { throw BrowserSyncError.invalidResponse }
            revision += 1
            records[mutation.key] = .init(id: mutation.id, kind: mutation.kind, deviceId: request.device.id, revision: revision, deleted: mutation.deleted, payload: mutation.payload, updatedAt: "2026-11-15T00:00:00.000Z")
            acknowledged.append(.init(id: mutation.id, kind: mutation.kind, revision: revision))
        }
        let changes = records.values.filter { $0.revision > request.cursor }.sorted { $0.revision < $1.revision }
        return .init(version: 1, cursor: revision, changes: changes, acknowledged: acknowledged, conflicts: [], devices: [request.device], hasMore: false)
    }
}

#if canImport(ChromiumBridge)
private final class SyncFaultFiles: VaultFileAccess {
    var rejectSites = false
    var siteWrites = 0
    private let files = SecureVaultFiles()
    func exists(_ url: URL) -> Bool { files.exists(url) }
    func prepareDirectory(_ url: URL) throws { try files.prepareDirectory(url) }
    func read(_ url: URL) throws -> Data { try files.read(url) }
    func writeAtomically(_ data: Data, to url: URL) throws {
        if url.lastPathComponent == "library-sites-v1.ctvault" {
            if rejectSites { throw VaultError.fileAccess }
            siteWrites += 1
        }
        try files.writeAtomically(data, to: url)
    }
    func remove(_ url: URL) throws { try files.remove(url) }
    func hasEncryptedRecords(in directory: URL) throws -> Bool { try files.hasEncryptedRecords(in: directory) }
}
#endif
