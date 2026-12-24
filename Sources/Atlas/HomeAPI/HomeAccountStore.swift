import Foundation
import Observation

/// App-wide household authentication. It never shares tokens with Chromium.
@MainActor @Observable
final class HomeAccountStore {
    static let shared = HomeAccountStore()
    private(set) var state: HomeAccountState = .signedOut
    private(set) var user: HomeUser?
    private(set) var endpoint: HomeEndpoint?
    private(set) var message: String?
    private(set) var lastVerified: Date?
    private(set) var hasPendingRevocation = false
    private(set) var hasInvitation = false
    private(set) var registrationMayHaveCompleted = false

    var isBusy: Bool { [.discovering, .signingIn, .signingOut].contains(state) || restoring }
    var canUseHomeFeatures: Bool { state == .connected && (record?.account?.session.accessExpiresAt ?? .distantPast) > clock() }
    var statusLabel: String {
        switch state {
        case .signedOut: "Not signed in"
        case .discovering: "Finding Private Home…"
        case .signingIn: "Signing in…"
        case .connected: "Connected"
        case .offline: "Offline"
        case .needsSignIn: "Sign in again"
        case .storageLocked: "Storage locked"
        case .signingOut: "Signing out…"
        case .serviceUnavailable: "Home service unavailable"
        }
    }

    @ObservationIgnored private let vault: EncryptedVault
    @ObservationIgnored private let discovery: any HomeEndpointDiscovering
    @ObservationIgnored private let apiFactory: @Sendable (HomeEndpoint) -> any HomeAccountAPI
    @ObservationIgnored private let invitations: any HomeInvitationLoading
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var record: HomeAccountRecord?
    @ObservationIgnored private var generation = UUID()
    private var restoring = false
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var invitation: HomeInvitation?

    init(vault: EncryptedVault? = nil, discovery: any HomeEndpointDiscovering = LocalHomeDiscovery(),
         invitations: any HomeInvitationLoading = HomeInvitationLoader(),
         apiFactory: @escaping @Sendable (HomeEndpoint) -> any HomeAccountAPI = { HomeAuthClient(endpoint: $0) },
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.vault = vault ?? .shared; self.discovery = discovery; self.invitations = invitations; self.apiFactory = apiFactory; self.clock = clock
    }

    /// No OS authorization is initiated here. The app's existing async vault unlock
    /// flow calls this again when encrypted storage becomes ready.
    func restore(force: Bool = false) async {
        guard !isBusy, force || !restored else { return }
        restoring = true
        defer { restoring = false }
        do {
            let saved = try vault.read(HomeAccountRecord.self, key: "home-account-session")
            record = saved; endpoint = saved?.endpoint
            hasPendingRevocation = saved?.pendingRevocation != nil
            restored = true
            if hasPendingRevocation {
                user = nil; state = .signedOut
                message = "Signed out on this Mac. Server revocation still needs confirmation."
                return
            }
            guard let saved, let account = saved.account else { user = nil; state = .signedOut; message = nil; return }
            user = account.user
            if saved.refreshPending { state = .needsSignIn; message = HomeAccountError.refreshUnconfirmed.localizedDescription; return }
            guard account.session.refreshExpiresAt > clock() else {
                state = .needsSignIn; message = HomeAccountError.unauthorized.localizedDescription; return
            }
            await verify(saved)
        } catch { handleStorage(error) }
    }

    func prepareSignIn() async {
        guard !isBusy, user == nil else { return }
        state = .discovering; message = nil
        let current = UUID(); generation = current
        do {
            invitation = try? await invitations.load()
            hasInvitation = invitation != nil
            let found = try await findReachableEndpoint()
            guard generation == current else { return }
            endpoint = found; state = .signedOut
        } catch {
            guard generation == current else { return }
            handle(error)
        }
    }

    /// The password exists only in this call and the HTTPS request body.
    func signIn(username: String, password: String) async {
        await authenticate(username: username, password: password, displayName: nil, creating: false)
    }

    func createAccount(username: String, password: String, displayName: String) async {
        await authenticate(username: username, password: password, displayName: displayName, creating: true)
    }

    func unlockStoredSession() async {
        do { try await vault.unlock(); await restore(force: true) }
        catch { handleStorage(error) }
    }

    private func authenticate(username: String, password: String, displayName: String?, creating: Bool) async {
        guard !isBusy else { return }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard HomeUser.validUsername(username), !password.isEmpty, password.utf8.count <= 1_024 else {
            message = HomeAccountError.invalidCredentials.localizedDescription; return
        }
        let current = UUID(); generation = current
        state = .signingIn; message = nil; registrationMayHaveCompleted = false
        do {
            try await vault.unlock()
            try Task.checkCancellation()
            if let pending = record, let refresh = pending.pendingRevocation {
                try await apiFactory(pending.endpoint).logout(refreshToken: refresh)
                try vault.remove(key: "home-account-session")
                record = nil; hasPendingRevocation = false
            }
            let found = try await findReachableEndpoint()
            guard generation == current else { return }
            let api = apiFactory(found)
            let response: HomeAuthResponse
            var consumedInvitation: HomeInvitation?
            if creating {
                guard let invite = try await invitations.load() else { throw HomeAccountError.invitationUnavailable }
                try invite.validate(now: clock())
                let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                response = try await api.register(inviteToken: invite.inviteToken, username: username, password: password,
                    displayName: name.isEmpty ? username : name, deviceName: "Meridian on Mac")
                consumedInvitation = invite
            } else { response = try await api.login(username: username, password: password, deviceName: "Meridian on Mac") }
            try response.validate()
            if let consumedInvitation {
                try? await invitations.removeIfUnchanged(consumedInvitation)
                invitation = nil; hasInvitation = false
            }
            guard generation == current, !Task.isCancelled else {
                try? await api.logout(refreshToken: response.session.refreshToken)
                return
            }
            let saved = HomeAccountRecord(endpoint: found, account: response)
            do { try vault.write(saved, key: "home-account-session") }
            catch {
                try? await api.logout(refreshToken: response.session.refreshToken)
                throw HomeAccountError.storageLocked
            }
            record = saved; endpoint = found; user = response.user
            restored = true; lastVerified = clock(); state = .connected; message = nil
        } catch {
            guard generation == current else { return }
            if creating, let failure = error as? HomeAccountError, [.offline, .serviceUnavailable, .invalidResponse].contains(failure) {
                registrationMayHaveCompleted = true
                handle(HomeAccountError.registrationUnconfirmed)
                return
            }
            if error is VaultError { handleStorage(error) } else { handle(error) }
        }
    }

    func refresh() async {
        guard !isBusy else { return }
        if let record, record.pendingRevocation != nil { await finishSignOut(); return }
        guard let record, record.account != nil else { await prepareSignIn(); return }
        restoring = true
        defer { restoring = false }
        await verify(record)
    }

    func signOut() async {
        guard !isBusy, let saved = record, let account = saved.account else {
            if hasPendingRevocation { await finishSignOut() }
            return
        }
        let pending = HomeAccountRecord(endpoint: saved.endpoint, account: nil, pendingRevocation: account.session.refreshToken)
        state = .signingOut
        do {
            try await vault.unlock()
            try vault.write(pending, key: "home-account-session")
            record = pending; user = nil; lastVerified = nil; hasPendingRevocation = true
            state = .signedOut
            await finishSignOut()
        } catch { handleStorage(error) }
    }

    func finishSignOut() async {
        guard !isBusy, let saved = record, let token = saved.pendingRevocation else { return }
        let current = UUID(); generation = current
        state = .signingOut; message = nil
        do {
            try await apiFactory(saved.endpoint).logout(refreshToken: token)
            guard generation == current else { return }
            try vault.remove(key: "home-account-session")
            record = nil; user = nil; hasPendingRevocation = false
            state = .signedOut; message = nil
        } catch {
            guard generation == current else { return }
            state = .signedOut; user = nil; hasPendingRevocation = true
            message = "Signed out on this Mac. Server revocation is pending; reconnect and finish sign-out."
        }
    }

    func cancelSignIn() {
        guard state == .signingIn || state == .discovering else { return }
        generation = UUID()
        state = user == nil ? .signedOut : .offline
    }

    private func verify(_ saved: HomeAccountRecord) async {
        guard let account = saved.account else { return }
        let current = UUID(); generation = current
        do {
            if saved.refreshPending { throw HomeAccountError.refreshUnconfirmed }
            if account.session.accessExpiresAt <= clock().addingTimeInterval(15) {
                try await rotate(saved, generation: current)
                return
            }
            let info: HomeSessionInfo
            do { info = try await apiFactory(saved.endpoint).me(accessToken: account.session.accessToken) }
            catch HomeAccountError.unauthorized { try await rotate(saved, generation: current); return }
            guard generation == current else { return }
            try info.user.validate()
            guard info.user.id == account.user.id, info.session.id == account.session.id else { throw HomeAccountError.invalidResponse }
            let credentials = HomeSessionCredentials(id: info.session.id, accessToken: account.session.accessToken,
                accessExpiresAt: info.session.accessExpiresAt, refreshToken: account.session.refreshToken, refreshExpiresAt: info.session.refreshExpiresAt)
            try credentials.validate(now: clock())
            let confirmed = HomeAccountRecord(endpoint: saved.endpoint, account: HomeAuthResponse(user: info.user, session: credentials))
            try vault.write(confirmed, key: "home-account-session")
            record = confirmed; user = info.user; endpoint = saved.endpoint
            lastVerified = clock(); state = .connected; message = nil
        } catch {
            guard generation == current else { return }
            if error is VaultError { handleStorage(error) } else { handle(error) }
        }
    }

    private func rotate(_ saved: HomeAccountRecord, generation current: UUID) async throws {
        guard let account = saved.account, account.session.refreshExpiresAt > clock() else { throw HomeAccountError.unauthorized }
        var pending = saved; pending.refreshPending = true
        // Persist intent before a one-time refresh. A lost acknowledgement must
        // never cause the old refresh token to be replayed on the next launch.
        try vault.write(pending, key: "home-account-session")
        record = pending
        do {
            let response = try await apiFactory(saved.endpoint).refresh(refreshToken: account.session.refreshToken)
            guard generation == current else { throw CancellationError() }
            try response.validate()
            guard response.user.id == account.user.id,
                  response.session.accessToken != account.session.accessToken,
                  response.session.refreshToken != account.session.refreshToken else { throw HomeAccountError.invalidResponse }
            let confirmed = HomeAccountRecord(endpoint: saved.endpoint, account: response)
            try vault.write(confirmed, key: "home-account-session")
            record = confirmed; user = response.user; lastVerified = clock(); state = .connected; message = nil
        } catch {
            state = .needsSignIn; message = HomeAccountError.refreshUnconfirmed.localizedDescription
            throw HomeAccountError.refreshUnconfirmed
        }
    }

    private func findReachableEndpoint() async throws -> HomeEndpoint {
        let candidates = try await discovery.candidates()
        var lastError: Error = HomeAccountError.offline
        for candidate in candidates.prefix(8) {
            try Task.checkCancellation()
            do { try await apiFactory(candidate).checkHealth(); return candidate }
            catch is CancellationError { throw CancellationError() }
            catch { lastError = error }
        }
        throw lastError
    }
    private func handleStorage(_ error: Error) {
        state = .storageLocked
        message = vault.state.message ?? HomeAccountError.storageLocked.localizedDescription
    }
    private func handle(_ error: Error) {
        let error = error as? HomeAccountError ?? (error is CancellationError ? .offline : .invalidResponse)
        switch error {
        case .unauthorized, .refreshUnconfirmed, .forbidden: state = .needsSignIn
        case .storageLocked: state = .storageLocked
        case .serviceUnavailable, .notConfigured, .notInstalled, .invalidCertificate, .invalidEndpoint: state = .serviceUnavailable
        case .invalidCredentials, .rateLimited, .invitationUnavailable, .usernameUnavailable, .registrationUnconfirmed: state = .signedOut
        default: state = .offline
        }
        message = error.localizedDescription
    }
}
