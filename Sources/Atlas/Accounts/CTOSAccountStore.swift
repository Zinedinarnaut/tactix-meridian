import Foundation
import Observation

/// Public ctOS identity. Its origin-scoped vault records never replace private
/// Home credentials, avatars, or website accounts, even if the user ID matches.
@MainActor @Observable final class CTOSAccountStore {
    static let shared = CTOSAccountStore()
    let endpoint: CTOSAccountEndpoint?
    private(set) var user: HomeUser?
    private(set) var state: CTOSAccountState
    private(set) var isBusy = false
    private(set) var message: String?
    private(set) var hasPendingRevocation = false
    private(set) var registrationMayHaveCompleted = false
    private(set) var lastVerified: Date?
    private(set) var pendingCleanupCount = 0
    private(set) var cleanupMessage: String?
    var isConfigured: Bool { endpoint != nil }
    var isAuthenticated: Bool { state == .connected && (record?.account?.session.accessExpiresAt ?? .distantPast) > clock() }
    var canUseAccount: Bool { isAuthenticated }
    var statusLabel: String {
        switch state {
        case .unconfigured: "Online account service is not configured"
        case .signedOut: "Not signed in"
        case .signingIn: "Signing in…"
        case .connected: "Signed in"
        case .offline: "Offline"
        case .needsSignIn: "Sign in again"
        case .storageLocked: "Storage locked"
        case .signingOut: "Signing out…"
        case .unavailable: "Account service unavailable"
        }
    }
    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let apiFactory: @Sendable (CTOSAccountEndpoint) -> any CTOSAccountAPI
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var record: CTOSAccountRecord?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var rotationPaused = false
    private static let rotationLeadTime: TimeInterval = 45
    @ObservationIgnored private var registering = false
    @ObservationIgnored private var cleaningUp = false
    @ObservationIgnored private var unsavedCleanup: [CTOSAccountRevocation] = []

    init(endpoint: CTOSAccountEndpoint? = CTOSAccountConfiguration.endpoint(), vault: EncryptedVault? = nil,
         apiFactory: @escaping @Sendable (CTOSAccountEndpoint) -> any CTOSAccountAPI = { CTOSAccountClient(endpoint: $0) },
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.endpoint = endpoint; self.vault = vault ?? .shared; self.apiFactory = apiFactory; self.clock = clock
        state = endpoint == nil ? .unconfigured : .signedOut
        if endpoint == nil { message = CTOSAccountError.notConfigured.localizedDescription }
    }

    func restore(force: Bool = false) async {
        if let refreshTask { await refreshTask.value; return }
        guard let endpoint, !isBusy, force || !restored else { return }
        do {
            let saved = try vault.read(CTOSAccountRecord.self, key: endpoint.recordKey)
            guard saved == nil || saved?.endpoint == endpoint else { throw CTOSAccountError.invalidResponse }
            pendingCleanupCount = try cleanupQueue(endpoint).revocations.count + unsavedCleanup.count
            record = saved; restored = true; user = saved?.account?.user
            hasPendingRevocation = saved?.pendingRevocation != nil
            if hasPendingRevocation { user = nil; state = .signedOut; message = "Signed out here. Server revocation still needs confirmation."; return }
            if saved?.refreshPending == true { requireSignIn(.refreshUnconfirmed); return }
            guard saved?.account != nil else { state = .signedOut; return }
            await refresh()
        } catch { storageFailed(error) }
    }

    func signIn(username: String, password: String) async { await authenticate(username: username, password: password, displayName: nil) }
    func register(username: String, password: String, displayName: String) async { await authenticate(username: username, password: password, displayName: displayName) }

    /// An opaque operation guard; credentials remain private to this store.
    var authenticationContext: UUID { generation }

    func acceptExternalAuthentication(_ response: HomeAuthResponse, context: UUID, expectedUserID: String?, expectedUsername: String? = nil) async throws {
        guard let endpoint else { throw CTOSAccountError.notConfigured }
        do {
            try response.validate()
            if let expectedUsername, response.user.username != expectedUsername { throw CTOSAccountError.invalidResponse }
            guard generation == context, !Task.isCancelled, !hasPendingRevocation, !isBusy,
                  expectedUserID == user?.id,
                  expectedUserID == nil || response.user.id == expectedUserID else { throw CancellationError() }
            try await vault.unlock()
            guard generation == context, !Task.isCancelled, !hasPendingRevocation, !isBusy,
                  expectedUserID == user?.id else { throw CancellationError() }
            let previous = record?.account
            let saved = CTOSAccountRecord(endpoint: endpoint, account: response)
            try vault.write(saved, key: endpoint.recordKey)
            record = saved; user = response.user; state = .connected; lastVerified = clock(); restored = true
            generation = UUID(); message = nil
            if let previous, previous.session.id != response.session.id { await enqueueCleanup(previous) }
        } catch {
            await enqueueCleanup(response)
            throw error
        }
    }

    func signInWithPasskey(username: String, open: (URL) async throws -> Void) async throws {
        guard let endpoint, !endpoint.isTemporaryTunnel else { throw CTOSAccountError.notConfigured }
        guard !isAuthenticated, !isBusy, !hasPendingRevocation else { throw CancellationError() }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let context = generation
        let previousUserID = user?.id
        let client = CTOSAccountClient(endpoint: endpoint)
        let flow = try await client.startPasskeySignIn(username: username)
        try requirePasskeyContext(context)
        try await open(flow.verificationURL)
        let response = try await waitForPasskey(flow, context: context) {
            try await client.exchangePasskey(flow)
        }
        guard let signedIn = response.account else { throw CTOSAccountError.invalidResponse }
        // Adoption also revokes any newly issued session for a canceled or stale flow.
        try await acceptExternalAuthentication(signedIn, context: context, expectedUserID: previousUserID, expectedUsername: username)
    }

    func startPasskeyEnrollment(name: String, password: String, context: UUID) async throws -> CTOSPasskeyFlow {
        try await withPasskeySession(context: context) { endpoint, bearer in
            try await CTOSAccountClient(endpoint: endpoint).startPasskeyRegistration(name: name, password: password, bearer: bearer)
        }
    }

    func finishPasskeyEnrollment(_ flow: CTOSPasskeyFlow, context: UUID) async throws {
        let response = try await waitForPasskey(flow, context: context) {
            try await withPasskeySession(context: context) { endpoint, bearer in
                try await CTOSAccountClient(endpoint: endpoint).exchangePasskey(flow, bearer: bearer)
            }
        }
        guard response.account == nil else { throw CTOSAccountError.invalidResponse }
    }

    func loadPasskeys(context: UUID) async throws -> [CTOSPasskeyCredential] {
        try await withPasskeySession(context: context) { endpoint, bearer in
            try await CTOSAccountClient(endpoint: endpoint).passkeyCredentials(bearer: bearer)
        }
    }

    func removePasskey(id: UUID, password: String, context: UUID) async throws {
        try await withPasskeySession(context: context) { endpoint, bearer in
            try await CTOSAccountClient(endpoint: endpoint).removePasskey(id: id, password: password, bearer: bearer)
        }
    }

    private func requirePasskeyContext(_ context: UUID) throws {
        try Task.checkCancellation()
        guard generation == context, !hasPendingRevocation else { throw CancellationError() }
    }

    private func withPasskeySession<T>(context: UUID, _ operation: (CTOSAccountEndpoint, String) async throws -> T) async throws -> T {
        try requirePasskeyContext(context)
        let result = try await withAuthenticatedSession { endpoint, bearer in
            try requirePasskeyContext(context)
            guard !endpoint.isTemporaryTunnel else { throw CTOSAccountError.notConfigured }
            return try await operation(endpoint, bearer)
        }
        try requirePasskeyContext(context)
        return result
    }

    private func waitForPasskey(_ flow: CTOSPasskeyFlow, context: UUID,
                                exchange: () async throws -> CTOSPasskeyExchange) async throws -> CTOSPasskeyExchange {
        let clock = ContinuousClock()
        while clock.now < flow.deadline {
            try requirePasskeyContext(context)
            let response = try await exchange()
            switch response.status {
            case .complete: return response
            case .failed: throw CTOSPasskeyError.failed
            case .pending:
                guard response.account == nil else { throw CTOSAccountError.invalidResponse }
                try await clock.sleep(until: min(clock.now + .seconds(2), flow.deadline))
            }
        }
        throw CTOSPasskeyError.expired
    }

    private func authenticate(username: String, password: String, displayName: String?) async {
        guard let endpoint else { message = CTOSAccountError.notConfigured.localizedDescription; return }
        guard !isBusy else { return }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let registering = displayName != nil
        self.registering = registering
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? username
        guard HomeUser.validUsername(username), !password.isEmpty, password.utf8.count <= 1_024,
              !registering || ((12...1_024).contains(password.utf8.count) && (1...80).contains(name.unicodeScalars.count)
                              && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)) else {
            message = CTOSAccountError.invalidCredentials.localizedDescription; return
        }
        guard !hasPendingRevocation else { message = "Finish signing out before signing in again."; return }
        let token = UUID(); generation = token; isBusy = true; state = .signingIn; message = nil; registrationMayHaveCompleted = false
        defer { if generation == token { isBusy = false } }
        let api = apiFactory(endpoint)
        do {
            try await vault.unlock()
            try Task.checkCancellation()
            guard generation == token else { return }
            let response: HomeAuthResponse
            if registering { response = try await api.register(username: username, password: password, displayName: name, deviceName: Self.deviceName) }
            else { response = try await api.login(username: username, password: password, deviceName: Self.deviceName) }
            try response.validate()
            guard generation == token, !Task.isCancelled else {
                // A canceled successful request must not overwrite a newer login.
                // Cleanup uses its own task because the calling task is canceled.
                await enqueueCleanup(response)
                return
            }
            let saved = CTOSAccountRecord(endpoint: endpoint, account: response)
            do { try vault.write(saved, key: endpoint.recordKey) }
            catch {
                await enqueueCleanup(response)
                throw error
            }
            guard generation == token, !Task.isCancelled else { return }
            record = saved; user = response.user; state = .connected; lastVerified = clock(); restored = true
        } catch is CancellationError {
            guard generation == token else { return }
            state = user == nil ? .signedOut : .offline
            if registering { registrationMayHaveCompleted = true; message = CTOSAccountError.registrationUnconfirmed.localizedDescription }
        } catch {
            guard generation == token else { return }
            if error is VaultError { storageFailed(error) }
            else {
                state = .signedOut
                let failure = Self.accountError(error)
                if registering && [.offline, .invalidResponse, .unavailable].contains(failure) {
                    registrationMayHaveCompleted = true; message = CTOSAccountError.registrationUnconfirmed.localizedDescription
                } else { message = failure.localizedDescription }
            }
        }
    }

    #if os(macOS)
    /// Only an already submitted rotation must finish before the app exits.
    /// A read-only verification can finish or be interrupted without waiting.
    func prepareForQuit() -> Task<Void, Never>? {
        rotationPaused = true
        return record?.refreshPending == true ? refreshTask : nil
    }
    func cancelQuit() { rotationPaused = false }
    #endif

    /// Browser sync, artwork and account verification can all need a new token
    /// at once. Share one rotation, owned by the account even if a view closes.
    func refresh() async {
        if let refreshTask { await refreshTask.value; return }
        guard !rotationPaused, !Task.isCancelled, let endpoint, !isBusy, !hasPendingRevocation,
              let saved = record, let existing = saved.account else { return }
        guard !saved.refreshPending else { requireSignIn(.refreshUnconfirmed); return }
        guard existing.session.refreshExpiresAt > clock() else { requireSignIn(.unauthorized); return }
        let token = generation
        isBusy = true
        let task = Task {
            defer {
                if generation == token { isBusy = false }
                refreshTask = nil
            }
            await verifyOrRotate(existing, endpoint: endpoint, token: token)
        }
        refreshTask = task
        await task.value
    }

    private func verifyOrRotate(_ existing: HomeAuthResponse, endpoint: CTOSAccountEndpoint, token: UUID) async {
        let api = apiFactory(endpoint)
        var rotating = false
        do {
            // A Mac waking up offline must not spend a single-use refresh token.
            // Check the non-mutating account endpoint first, even after expiry.
            // An expired access token normally produces a 401 here.
            let due = existing.session.accessExpiresAt.timeIntervalSince(clock()) <= Self.rotationLeadTime
            do {
                let info = try await api.me(accessToken: existing.session.accessToken)
                guard info.user.id == existing.user.id, info.session.id == existing.session.id else { throw CTOSAccountError.invalidResponse }
                guard generation == token else { return }
                guard info.session.accessExpiresAt > clock(), info.session.refreshExpiresAt > clock() else { throw CTOSAccountError.unauthorized }
                if !due && info.session.accessExpiresAt.timeIntervalSince(clock()) > Self.rotationLeadTime {
                    let credentials = HomeSessionCredentials(id: existing.session.id, accessToken: existing.session.accessToken,
                        accessExpiresAt: info.session.accessExpiresAt, refreshToken: existing.session.refreshToken,
                        refreshExpiresAt: info.session.refreshExpiresAt)
                    let updated = CTOSAccountRecord(endpoint: endpoint, account: HomeAuthResponse(user: info.user, session: credentials))
                    try vault.write(updated, key: endpoint.recordKey)
                    record = updated; user = info.user
                    state = .connected; lastVerified = clock(); message = nil
                    return
                }
            } catch CTOSAccountError.unauthorized { /* Verify through rotation below. */ }
            guard generation == token, !rotationPaused else { return }
            // Persist before sending a one-use refresh; an ambiguous result
            // can never replay the previous refresh token after restart.
            let pending = CTOSAccountRecord(endpoint: endpoint, account: existing, refreshPending: true)
            try vault.write(pending, key: endpoint.recordKey); record = pending; rotating = true
            let response = try await api.refresh(refreshToken: existing.session.refreshToken)
            try response.validate()
            guard generation == token, !Task.isCancelled else { return }
            guard response.user.id == existing.user.id, response.session.id == existing.session.id,
                  response.session.accessToken != existing.session.accessToken,
                  response.session.refreshToken != existing.session.refreshToken else { throw CTOSAccountError.invalidResponse }
            let updated = CTOSAccountRecord(endpoint: endpoint, account: response)
            try vault.write(updated, key: endpoint.recordKey)
            record = updated; user = response.user; state = .connected; lastVerified = clock(); message = nil
        } catch {
            guard generation == token else { return }
            if rotating { requireSignIn(.refreshUnconfirmed) }
            else if error is VaultError { storageFailed(error) }
            else if Self.accountError(error) == .unauthorized { requireSignIn(.unauthorized) }
            else { state = .offline; message = Self.accountError(error).localizedDescription }
        }
    }

    func signOut() async {
        guard let endpoint, !isBusy else { return }
        if hasPendingRevocation { await finishSignOut(); return }
        guard let existing = record?.account else { return }
        do {
            let pending = CTOSAccountRecord(endpoint: endpoint, account: nil, pendingRevocation: existing.session.refreshToken)
            try vault.write(pending, key: endpoint.recordKey)
            generation = UUID(); record = pending; user = nil; lastVerified = nil; hasPendingRevocation = true; state = .signedOut
            await finishSignOut()
        } catch { storageFailed(error) }
    }
    func finishSignOut() async {
        guard let endpoint, !isBusy else { return }
        guard let pending = record?.pendingRevocation else { await retryPendingCleanup(); return }
        let token = generation; isBusy = true; state = .signingOut
        defer { if generation == token { isBusy = false } }
        do {
            try await apiFactory(endpoint).logout(refreshToken: pending)
            guard generation == token else { return }
            try vault.remove(key: endpoint.recordKey)
            record = nil; user = nil; hasPendingRevocation = false; state = .signedOut; message = nil
        } catch {
            guard generation == token else { return }
            state = .signedOut; message = "Signed out here. Reconnect to confirm server revocation."
        }
    }
    func cancelAuthentication() {
        guard state == .signingIn else { return }
        if registering { registrationMayHaveCompleted = true; message = CTOSAccountError.registrationUnconfirmed.localizedDescription }
        generation = UUID(); isBusy = false; state = user == nil ? .signedOut : .offline
    }
    func unlockStoredSession() async {
        do { try await vault.unlock(); await retryPendingCleanup(); await restore(force: true) }
        catch { storageFailed(error) }
    }
    /// Internal account-scoped operations never expose a token as observable UI state.
    func withAuthenticatedSession<T>(_ operation: (CTOSAccountEndpoint, String) async throws -> T) async throws -> T {
        await restore()
        guard let endpoint, let principal = user?.id, !hasPendingRevocation else { throw CTOSAccountError.unauthorized }
        try Task.checkCancellation()
        let context = generation
        if !isAuthenticated || (record?.account?.session.accessExpiresAt.timeIntervalSince(clock()) ?? 0) <= Self.rotationLeadTime {
            await refresh()
        }
        try Task.checkCancellation()
        guard generation == context, user?.id == principal, isAuthenticated, let token = record?.account?.session.accessToken else { throw CTOSAccountError.unauthorized }
        let result: T
        do { result = try await operation(endpoint, token) }
        catch CTOSAccountError.unauthorized {
            try Task.checkCancellation()
            guard generation == context else { throw CTOSAccountError.unauthorized }
            if token == record?.account?.session.accessToken { await refresh() }
            try Task.checkCancellation()
            guard generation == context, user?.id == principal, isAuthenticated, let replacement = record?.account?.session.accessToken else { throw CTOSAccountError.unauthorized }
            result = try await operation(endpoint, replacement)
        }
        guard generation == context, user?.id == principal, isAuthenticated, !hasPendingRevocation else { throw CTOSAccountError.unauthorized }
        return result
    }
    /// Cleanup has its own encrypted record so a canceled, stale response can
    /// never overwrite or revoke a newer local sign-in record.
    private func enqueueCleanup(_ response: HomeAuthResponse) async {
        guard let endpoint else { return }
        let revocation = CTOSAccountRevocation(sessionID: response.session.id, refreshToken: response.session.refreshToken)
        do {
            var queue = try cleanupQueue(endpoint)
            if !queue.revocations.contains(where: { $0.refreshToken == revocation.refreshToken }) { queue.revocations.append(revocation) }
            try vault.write(queue, key: endpoint.cleanupRecordKey)
            pendingCleanupCount = queue.revocations.count + unsavedCleanup.count
        } catch {
            if !unsavedCleanup.contains(where: { $0.refreshToken == revocation.refreshToken }) { unsavedCleanup.append(revocation) }
            pendingCleanupCount = max(pendingCleanupCount, unsavedCleanup.count)
            cleanupMessage = "Unlock saved data to finish revoking an earlier sign-in."
            return
        }
        // The initiating request may be canceled; this independent operation
        // can finish or leave its durable queue ready for an explicit retry.
        let cleanup = Task { [weak self] in await self?.retryPendingCleanup() }
        await cleanup.value
    }
    func retryPendingCleanup() async {
        guard let endpoint, !cleaningUp else { return }
        cleaningUp = true
        defer { cleaningUp = false }
        do {
            if !unsavedCleanup.isEmpty {
                var queue = try cleanupQueue(endpoint)
                for value in unsavedCleanup where !queue.revocations.contains(where: { $0.refreshToken == value.refreshToken }) { queue.revocations.append(value) }
                try vault.write(queue, key: endpoint.cleanupRecordKey)
                unsavedCleanup.removeAll()
            }
            while true {
                var queue = try cleanupQueue(endpoint)
                pendingCleanupCount = queue.revocations.count
                guard let next = queue.revocations.first else { cleanupMessage = nil; return }
                try await apiFactory(endpoint).logout(refreshToken: next.refreshToken)
                // Merge against the latest queue after awaiting the network;
                // another canceled response may have queued its own session.
                queue = try cleanupQueue(endpoint)
                queue.revocations.removeAll { $0.refreshToken == next.refreshToken }
                if queue.revocations.isEmpty { try vault.remove(key: endpoint.cleanupRecordKey) }
                else { try vault.write(queue, key: endpoint.cleanupRecordKey) }
                pendingCleanupCount = queue.revocations.count
            }
        } catch { cleanupMessage = "An earlier sign-in still needs server revocation. Reconnect and retry." }
    }
    private func cleanupQueue(_ endpoint: CTOSAccountEndpoint) throws -> CTOSAccountCleanupQueue {
        let queue = try vault.read(CTOSAccountCleanupQueue.self, key: endpoint.cleanupRecordKey)
            ?? CTOSAccountCleanupQueue(endpoint: endpoint, revocations: [])
        guard queue.endpoint == endpoint else { throw CTOSAccountError.invalidResponse }
        return queue
    }
    private func requireSignIn(_ error: CTOSAccountError) { user = nil; state = .needsSignIn; message = error.localizedDescription }
    private func storageFailed(_ error: Error) { user = nil; state = .storageLocked; message = CTOSAccountError.storageLocked.localizedDescription }
    private static func accountError(_ error: Error) -> CTOSAccountError {
        if let error = error as? CTOSAccountError { return error }
        if error is DecodingError || error is HomeAccountError { return .invalidResponse }
        return .offline
    }
    private static var deviceName: String {
        #if os(iOS)
        "TACTIX Meridian on iPhone"
        #else
        "TACTIX Meridian on Mac"
        #endif
    }
}
