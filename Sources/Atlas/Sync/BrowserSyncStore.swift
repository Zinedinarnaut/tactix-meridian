import CryptoKit
import Foundation
import Observation

@MainActor protocol BrowserSyncLibrary: AnyObject {
    var storageAvailable: Bool { get }
    func syncSnapshot() -> BrowserSyncSnapshot
    func applySync(_ records: [BrowserSyncRecord]) throws
}

@MainActor @Observable final class BrowserSyncStore {
    static let shared = BrowserSyncStore()
    private(set) var enabled: Bool
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var message: String?
    private(set) var remoteTabs: [BrowserRemoteTab] = []
    private(set) var linkedAccountID: String?
    private(set) var profileMismatch = false
    @ObservationIgnored private let account: CTOSAccountStore
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let api: any BrowserSyncAPI
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var library: (any BrowserSyncLibrary)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var syncAgain = false

    init(account: CTOSAccountStore? = nil, vault: EncryptedVault? = nil, library: (any BrowserSyncLibrary)? = nil,
         api: any BrowserSyncAPI = BrowserSyncClient(), defaults: UserDefaults = .standard) {
        self.account = account ?? .shared; self.vault = vault ?? .shared; self.api = api; self.defaults = defaults
        enabled = defaults.object(forKey: "Atlas.sync.enabled") as? Bool ?? true
        #if os(macOS)
        self.library = library ?? MacBrowserSyncAdapter(library: .shared)
        #else
        self.library = library
        #endif
    }
    func attach(_ library: any BrowserSyncLibrary) { self.library = library }
    func start() {
        guard !running else { scheduleSync(); return }
        running = true
        observer = NotificationCenter.default.addObserver(forName: .atlasLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        }
        scheduleSync()
    }
    func stop() {
        running = false; syncAgain = false; timer?.invalidate(); timer = nil
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        debounce?.cancel(); debounce = nil; syncTask?.cancel(); syncTask = nil
    }
    func accountChanged() {
        syncTask?.cancel(); debounce?.cancel(); remoteTabs = []; lastSynced = nil
        linkedAccountID = nil; profileMismatch = false; message = nil
        scheduleSync()
    }
    func setEnabled(_ value: Bool) {
        enabled = value; defaults.set(value, forKey: "Atlas.sync.enabled")
        if value { scheduleSync() }
        else {
            debounce?.cancel(); syncTask?.cancel(); syncAgain = false
            message = nil; remoteTabs = []; profileMismatch = false
        }
    }
    func scheduleSync() {
        guard running, enabled else { return }
        if isSyncing { syncAgain = true; return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            guard !self.isSyncing else { self.syncAgain = true; return }
            self.syncTask = Task { [weak self] in await self?.syncNow() }
        }
    }
    func syncNow() async {
        guard enabled, !isSyncing, let library, library.storageAvailable else { return }
        isSyncing = true
        defer {
            isSyncing = false
            if syncAgain { syncAgain = false; scheduleSync() }
        }
        // A locked library returns no tabs. Never interpret a failure while
        // awaiting verification or an exchange as the user closing those tabs.
        func libraryReady() -> Bool {
            !Task.isCancelled && enabled && self.library === library && library.storageAvailable
        }
        await account.restore()
        guard libraryReady() else { return }
        if account.user != nil && !account.isAuthenticated {
            await account.refresh()
            guard libraryReady() else { return }
        }
        guard let userID = account.user?.id, let endpoint = account.endpoint, account.isAuthenticated else {
            remoteTabs = []; linkedAccountID = nil; message = "Sign in to sync your saved sites and tabs."; return
        }
        do {
            let existingOwner = try vault.read(String.self, key: "atlas-sync-owner")
            profileMismatch = existingOwner != nil && existingOwner != userID
            guard existingOwner == nil || existingOwner == userID else { throw BrowserSyncError.profileMismatch }
            if existingOwner == nil { try vault.write(userID, key: "atlas-sync-owner") }
            let key = Self.recordKey(origin: endpoint.origin, userID: userID)
            let deviceID: UUID
            if let saved = try vault.read(UUID.self, key: "atlas-sync-device-id") { deviceID = saved }
            else { deviceID = UUID(); try vault.write(deviceID, key: "atlas-sync-device-id") }
            var state = try vault.read(BrowserSyncLocalState.self, key: key)
                ?? BrowserSyncLocalState(userID: userID, deviceID: deviceID)
            guard state.version == 1, state.userID == userID, state.deviceID == deviceID else { throw BrowserSyncError.invalidResponse }
            linkedAccountID = userID
            for _ in 0..<48 {
                guard libraryReady(), account.user?.id == userID, account.isAuthenticated else { return }
                if state.pending == nil {
                    let snapshot = library.syncSnapshot()
                    let mutations = Self.mutations(snapshot, state: state)
                    var request = BrowserSyncRequest(device: .init(id: deviceID, name: Self.deviceName, platform: Self.platform), cursor: state.cursor, mutations: Array(mutations.prefix(200)))
                    while try JSONEncoder().encode(request).count > 250_000, !request.mutations.isEmpty { request.mutations.removeLast() }
                    state.pending = BrowserSyncPending(request: request, captured: snapshot.values)
                    // Retrying a lost acknowledgement uses this exact request and base revisions.
                    try vault.write(state, key: key)
                }
                guard let pending = state.pending else { throw BrowserSyncError.invalidResponse }
                let response = try await account.withAuthenticatedSession { endpoint, token in
                    // Obtaining the bearer can itself suspend for renewal.
                    guard libraryReady(), account.user?.id == userID else { throw CancellationError() }
                    return try await api.exchange(pending.request, endpoint: endpoint, accessToken: token)
                }
                guard libraryReady(), account.user?.id == userID, account.isAuthenticated else { return }
                try Self.validate(response, request: pending.request)
                for conflict in response.conflicts where conflict.current == nil {
                    state.records.removeValue(forKey: BrowserSyncWire.key(conflict.kind, conflict.id))
                }
                let now = library.syncSnapshot()
                var candidates: [BrowserSyncRecord] = []
                for acknowledgement in response.acknowledged {
                    guard let mutation = pending.request.mutations.first(where: { $0.id == acknowledgement.id && $0.kind == acknowledgement.kind }) else { throw BrowserSyncError.invalidResponse }
                    let record = BrowserSyncRecord(id: mutation.id, kind: mutation.kind, deviceId: deviceID,
                        revision: acknowledgement.revision, deleted: mutation.deleted, payload: mutation.payload,
                        updatedAt: BrowserSyncWire.timestamp(Date()))
                    candidates.append(record)
                }
                candidates += response.changes + response.conflicts.compactMap(\.current)
                // Acknowledgements may be beyond the current feed page. Never regress a cached revision.
                var newest: [String: BrowserSyncRecord] = [:]
                for record in candidates where record.revision >= (state.records[record.key]?.revision ?? 0) {
                    if record.revision >= (newest[record.key]?.revision ?? 0) { newest[record.key] = record }
                }
                var toApply: [BrowserSyncRecord] = []
                for record in newest.values {
                    guard record.kind != .tab else { continue }
                    if !record.deleted && now.deletedKeys.contains(record.key) { continue }
                    // A feed echo can trail an acknowledgement. It must not erase
                    // an unsent edit merely because this packet handled other rows.
                    if let cached = state.records[record.key], cached.revision == record.revision,
                       now.values[record.key] != cached.payload { continue }
                    if record.kind == .history, !record.deleted, let remote = record.payload,
                       let local = now.values[record.key], local.date > remote.date { continue }
                    // Preserve edits made while this request was in flight; retry them against the new revision.
                    if now.values[record.key] == pending.captured[record.key] || now.values[record.key] == record.payload {
                        toApply.append(record)
                    }
                }
                try library.applySync(toApply)
                for record in newest.values { state.records[record.key] = record }
                let afterApply = library.syncSnapshot()
                state.observed = afterApply.values
                // Track genuine local removals while ignoring records evicted by
                // the local history cap or never materialized on this device.
                for key in Set(now.values.keys).union(pending.captured.keys) where now.values[key] != pending.captured[key] {
                    state.observed[key] = pending.captured[key]
                }
                state.devices = response.devices; state.cursor = response.cursor; state.pending = nil; state.lastSynced = Date()
                try vault.write(state, key: key)
                lastSynced = state.lastSynced; message = nil; publishRemoteTabs(state)
                let remaining = Self.mutations(library.syncSnapshot(), state: state)
                if !response.hasMore && remaining.isEmpty { return }
            }
            message = "More changes are queued. Sync will continue shortly."
        } catch is CancellationError { }
        catch {
            if account.user?.id == userID {
                message = (error as? LocalizedError)?.errorDescription ?? BrowserSyncError.unavailable.localizedDescription
            }
        }
    }
    static func recordKey(origin: String, userID: String) -> String {
        "atlas-browser-sync-" + SHA256.hash(data: Data((origin + "/" + userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func mutations(_ snapshot: BrowserSyncSnapshot, state: BrowserSyncLocalState) -> [BrowserSyncMutation] {
        #if ATLAS_RUST_DOT
        if let plan = SyncMutationPlanner.plan(snapshot, state: state) { return plan }
        #endif
        return swiftMutations(snapshot, state: state)
    }

    // Original planner for iOS, plain SwiftPM and unexpected input/ABI failures.
    static func swiftMutations(_ snapshot: BrowserSyncSnapshot, state: BrowserSyncLocalState) -> [BrowserSyncMutation] {
        var result: [BrowserSyncMutation] = []
        for key in snapshot.values.keys.sorted() {
            guard !snapshot.deletedKeys.contains(key) else { continue }
            guard let payload = snapshot.values[key], let kind = snapshot.kinds[key], let id = snapshot.ids[key] else { continue }
            let previous = state.records[key]
            if previous?.deleted != false || previous?.payload != payload {
                result.append(.init(id: id, kind: kind, baseRevision: previous?.revision ?? 0, deleted: false, payload: payload))
            }
        }
        for key in snapshot.deletedKeys.sorted() {
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let kind = BrowserSyncKind(rawValue: String(parts[0])), kind != .tab,
                  let id = UUID(uuidString: String(parts[1])) else { continue }
            let record = state.records[key]
            result.append(.init(id: id, kind: kind, baseRevision: record?.revision ?? 0, deleted: true, payload: nil))
        }
        for record in state.records.values.sorted(by: { $0.key < $1.key }) where !record.deleted && record.kind == .tab && record.deviceId == state.deviceID {
            if state.observed[record.key] != nil && snapshot.values[record.key] == nil {
                result.append(.init(id: record.id, kind: record.kind, baseRevision: record.revision, deleted: true, payload: nil))
            }
        }
        return result
    }
    private static func validate(_ response: BrowserSyncResponse, request: BrowserSyncRequest) throws {
        guard response.version == 1, response.cursor >= request.cursor, response.changes.count <= 500,
              response.devices.count <= 32, response.acknowledged.count <= request.mutations.count,
              response.conflicts.count <= request.mutations.count else { throw BrowserSyncError.invalidResponse }
        for record in response.changes + response.conflicts.compactMap(\.current) {
            guard record.revision > 0, record.deleted == (record.payload == nil), BrowserSyncWire.date(record.updatedAt) != nil else { throw BrowserSyncError.invalidResponse }
            try record.payload?.validate()
        }
        for device in response.devices {
            guard device.name.unicodeScalars.count <= 64, ["macOS", "iOS", "Windows"].contains(device.platform) else { throw BrowserSyncError.invalidResponse }
        }
    }
    private func publishRemoteTabs(_ state: BrowserSyncLocalState) {
        remoteTabs = state.records.values.compactMap { record in
            guard record.kind == .tab, !record.deleted, record.deviceId != state.deviceID, let payload = record.payload else { return nil }
            return BrowserRemoteTab(id: record.id, title: payload.title, url: payload.url,
                deviceName: state.devices.first(where: { $0.id == record.deviceId })?.name ?? "Another device",
                updatedAt: BrowserSyncWire.date(record.updatedAt) ?? .distantPast)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    private static var platform: String {
        #if os(iOS)
        "iOS"
        #else
        "macOS"
        #endif
    }
    private static var deviceName: String { platform == "iOS" ? "TACTIX Meridian on iPhone" : "TACTIX Meridian on Mac" }
}
