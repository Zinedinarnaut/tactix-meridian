import CryptoKit
import Foundation
import Observation

/// Account appearance travels separately from optional browsing-history sync.
/// Pending writes are encrypted before transmission and replay with the same id.
@MainActor @Observable final class ProfileMediaSyncStore {
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var message: String?
    private var readyUserID: String?
    @ObservationIgnored private let account: CTOSAccountStore
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let library: any ProfileMediaLibrary
    @ObservationIgnored private let api: any ProfileMediaAPI
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rescheduleAfterRun = false

    init(account: CTOSAccountStore, vault: EncryptedVault, library: any ProfileMediaLibrary,
         api: any ProfileMediaAPI = ProfileMediaClient()) {
        self.account = account; self.vault = vault; self.library = library; self.api = api
    }
    func start() {
        guard !running else { scheduleSync(); return }
        running = true
        observer = NotificationCenter.default.addObserver(forName: .atlasProfileMediaChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync() }
        }
        scheduleSync()
    }
    func stop() {
        running = false; generation += 1; debounce?.cancel(); debounce = nil
        timer?.invalidate(); timer = nil
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
    }
    func accountChanged() {
        generation += 1; debounce?.cancel(); lastSynced = nil; message = nil; readyUserID = nil
        hydrateReadiness()
        scheduleSync()
    }
    func canEditAppearance(for userID: String?) -> Bool { userID == nil || userID == readyUserID }
    func scheduleSync() {
        guard running else { return }
        if isSyncing { rescheduleAfterRun = true; return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }
    func syncNow() async {
        guard !isSyncing, vault.state == .ready else { return }
        isSyncing = true
        let run = generation
        defer {
            isSyncing = false
            let again = run != generation || rescheduleAfterRun
            rescheduleAfterRun = false
            if again { scheduleSync() }
        }
        hydrateReadiness()
        await account.restore()
        // This timer also runs when library sharing is turned off. Resolve
        // interrupted sign-outs without requiring a visit to Settings.
        if account.hasPendingRevocation { await account.finishSignOut() }
        if account.pendingCleanupCount > 0 { await account.retryPendingCleanup() }
        guard !Task.isCancelled, run == generation else { return }
        if account.user != nil && !account.isAuthenticated { await account.refresh() }
        guard let userID = account.user?.id, let endpoint = account.endpoint else {
            message = nil; return
        }
        hydrateReadiness()
        guard account.isAuthenticated else { message = ProfileMediaError.unavailable.localizedDescription; return }
        let current = { [self] in !Task.isCancelled && run == generation && account.user?.id == userID && account.endpoint?.origin == endpoint.origin && account.isAuthenticated }
        do {
            let key = Self.recordKey(origin: endpoint.origin, userID: userID)
            var state = try vault.read(ProfileMediaLocalState.self, key: key)
                ?? ProfileMediaLocalState(userID: userID, origin: endpoint.origin)
            guard state.version == 1, state.userID == userID, state.origin == endpoint.origin else { throw ProfileMediaError.invalidResponse }
            readyUserID = Self.initialized(state) ? userID : nil
            for kind in ProfileMediaKind.allCases {
                var asset = state.assets[kind.rawValue] ?? ProfileMediaAssetState()
                guard asset.revision >= 0, asset.pending.map({ $0.version == 1 && $0.baseRevision == asset.revision }) ?? true else { throw ProfileMediaError.invalidResponse }
                // A downloaded image and the sync checkpoint live in separate encrypted
                // records. Reconcile a durable pre-apply journal before detecting edits.
                if let incoming = asset.incoming {
                    try incoming.record.validate(kind: kind)
                    guard incoming.record.revision >= asset.revision, asset.pending == nil else { throw ProfileMediaError.invalidResponse }
                    let digest = ProfileMediaDigest.of(try library.readMedia(kind, userID: userID))
                    if digest == ProfileMediaDigest.of(incoming.record.data) || digest != incoming.expectedDigest {
                        asset.revision = incoming.record.revision; asset.initialized = true
                        asset.observedDigest = ProfileMediaDigest.of(incoming.record.data)
                    }
                    asset.incoming = nil
                    state.assets[kind.rawValue] = asset; try vault.write(state, key: key)
                }
                // Bound conflict retries; the next poll continues a busy account.
                for _ in 0..<4 {
                    guard current() else { return }
                    let local = try library.readMedia(kind, userID: userID)
                    if asset.initialized && asset.pending == nil && ProfileMediaDigest.of(local) != asset.observedDigest {
                        asset.pending = ProfileMediaMutation(baseRevision: asset.revision, mutationId: UUID(), deleted: local == nil, dataBase64: local?.base64EncodedString())
                        state.assets[kind.rawValue] = asset
                        try vault.write(state, key: key)
                    }
                    if let pending = asset.pending {
                        let result = try await account.withAuthenticatedSession { actualEndpoint, token in
                            guard actualEndpoint.origin == endpoint.origin else { throw ProfileMediaError.changedAccount }
                            return try await api.put(pending, kind: kind, endpoint: actualEndpoint, accessToken: token)
                        }
                        guard current() else { return }
                        try result.record.validate(kind: kind)
                        let record = result.record
                        if result.accepted {
                            guard record.mutationId == pending.mutationId, record.revision > pending.baseRevision,
                                  record.deleted == pending.deleted, record.data == pending.data else { throw ProfileMediaError.invalidResponse }
                            // Keep a subsequent local edit; it becomes a new mutation against this revision.
                            asset.revision = record.revision; asset.observedDigest = ProfileMediaDigest.of(record.data)
                            asset.pending = nil
                        } else {
                            guard record.revision > pending.baseRevision else { throw ProfileMediaError.invalidResponse }
                            // This is an explicit unsent local change, not a stale cached image.
                            // Rebase it once against the accepted remote revision, preserving its exact bytes.
                            asset.revision = record.revision; asset.observedDigest = ProfileMediaDigest.of(record.data)
                            let newest = try library.readMedia(kind, userID: userID)
                            asset.pending = ProfileMediaMutation(baseRevision: record.revision, mutationId: UUID(), deleted: newest == nil, dataBase64: newest?.base64EncodedString())
                        }
                        state.assets[kind.rawValue] = asset; try vault.write(state, key: key)
                        continue
                    }
                    let record = try await account.withAuthenticatedSession { actualEndpoint, token in
                        guard actualEndpoint.origin == endpoint.origin else { throw ProfileMediaError.changedAccount }
                        return try await api.fetch(kind, revision: asset.initialized ? asset.revision : nil, endpoint: actualEndpoint, accessToken: token)
                    }
                    guard current() else { return }
                    guard let record else {
                        guard asset.initialized else { throw ProfileMediaError.invalidResponse }
                        break
                    }
                    try record.validate(kind: kind)
                    guard record.revision >= asset.revision else { throw ProfileMediaError.invalidResponse }
                    if record.revision == asset.revision, asset.initialized,
                       ProfileMediaDigest.of(record.data) != asset.observedDigest { throw ProfileMediaError.invalidResponse }
                    // A first local picture seeds an empty server. A populated account wins on
                    // a newly signed-in device, including an existing deletion tombstone.
                    if record.revision > 0 {
                        asset.incoming = ProfileMediaIncoming(record: record, expectedDigest: ProfileMediaDigest.of(local))
                        state.assets[kind.rawValue] = asset; try vault.write(state, key: key)
                        let applied = try await library.applyMedia(record.data, kind: kind, userID: userID, ifCurrent: local)
                        guard current() else { return }
                        // An open chooser can refuse a remote image without a local edit.
                        // Do not reinterpret the unchanged cached picture as a fresh upload.
                        if !applied {
                            let unchanged = try library.readMedia(kind, userID: userID) == local
                            if unchanged { return }
                        }
                    }
                    asset.initialized = true; asset.revision = record.revision
                    asset.observedDigest = ProfileMediaDigest.of(record.data)
                    asset.incoming = nil
                    state.assets[kind.rawValue] = asset; try vault.write(state, key: key)
                    if ProfileMediaDigest.of(try library.readMedia(kind, userID: userID)) == asset.observedDigest { break }
                }
            }
            guard current() else { return }
            readyUserID = Self.initialized(state) ? userID : nil
            lastSynced = Date(); message = state.assets.values.contains { $0.pending != nil } ? "Profile changes are queued. Sync will retry shortly." : nil
        } catch is CancellationError { }
        catch {
            if current() { message = (error as? LocalizedError)?.errorDescription ?? ProfileMediaError.unavailable.localizedDescription }
        }
    }
    static func recordKey(origin: String, userID: String) -> String {
        "atlas-profile-media-sync-" + SHA256.hash(data: Data((origin + "/" + userID).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func initialized(_ state: ProfileMediaLocalState) -> Bool {
        ProfileMediaKind.allCases.allSatisfy { state.assets[$0.rawValue]?.initialized == true && state.assets[$0.rawValue]?.incoming == nil }
    }
    private func hydrateReadiness() {
        guard vault.state == .ready, let userID = account.user?.id, let endpoint = account.endpoint else { readyUserID = nil; return }
        do {
            let state = try vault.read(ProfileMediaLocalState.self, key: Self.recordKey(origin: endpoint.origin, userID: userID))
            readyUserID = state.map { $0.version == 1 && $0.userID == userID && $0.origin == endpoint.origin && Self.initialized($0) } == true ? userID : nil
        } catch { readyUserID = nil }
    }
}
