import Foundation
import Observation

@MainActor @Observable final class PhoneHomeStore {
    static let shared = PhoneHomeStore()
    private(set) var user: HomeUser?
    private(set) var endpoint: HomeEndpoint?
    private(set) var isBusy = false
    private(set) var message: String?
    private(set) var statusLabel = "Not signed in"
    var hasConnectionProfile: Bool { endpoint != nil }
    var hasPendingRevocation: Bool { pendingRevocation != nil }
    private let vault: EncryptedVault
    private let apiFactory: @Sendable (HomeEndpoint) -> any HomeAccountAPI
    private var account: HomeAuthResponse?
    private var pendingRevocation: String?
    private var refreshUncertain = false
    private var generation = UUID()
    init(vault: EncryptedVault? = nil, apiFactory: @escaping @Sendable (HomeEndpoint) -> any HomeAccountAPI = { HomeAuthClient(endpoint: $0) }) {
        self.vault = vault ?? .shared; self.apiFactory = apiFactory
    }
    func restore() async {
        guard !isBusy else { return }
        do {
            if let record = try vault.read(HomeAccountRecord.self, key: "phone-home-session") {
                endpoint = record.endpoint; account = record.account; pendingRevocation = record.pendingRevocation; user = record.account?.user
                refreshUncertain = record.refreshPending
            } else if let profile = try vault.read(HomeConnectionProfile.self, key: "phone-home-profile") { endpoint = try profile.phoneEndpoint() }
            if pendingRevocation != nil { await finishRevocation(); return }
            if refreshUncertain { account = nil; user = nil; statusLabel = "Sign in again"; message = "The previous token refresh could not be confirmed. Sign in again to create a fresh session."; return }
            if account != nil { await refresh() }
        } catch { message = error.localizedDescription; statusLabel = "Storage unavailable" }
    }
    func importConnectionProfile(from url: URL) async throws {
        guard url.isFileURL else { throw HomeAccountError.invalidEndpoint }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 16_385) ?? Data()
        let profile = try HomeConnectionProfile.read(data)
        let endpoint = try profile.phoneEndpoint()
        guard !isBusy, account == nil, pendingRevocation == nil else { throw HomeAccountError.invalidEndpoint }
        try vault.write(profile, key: "phone-home-profile")
        generation = UUID(); self.endpoint = endpoint; message = nil; statusLabel = "Ready to sign in"
    }
    func signIn(username: String, password: String) async {
        guard !isBusy, account == nil, pendingRevocation == nil, let endpoint else { return }
        isBusy = true; message = nil
        let token = generation
        defer { isBusy = false }
        do {
            let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let response = try await apiFactory(endpoint).login(username: normalizedUsername, password: password, deviceName: "Meridian on iPhone")
            try response.validate()
            guard token == generation else { return }
            if Task.isCancelled {
                // A server may finish creating a session just as the form closes.
                // Keep only a durable revocation request, never activate that account.
                let pending = response.session.refreshToken
                try vault.write(HomeAccountRecord(endpoint: endpoint, account: nil, pendingRevocation: pending), key: "phone-home-session")
                pendingRevocation = pending; statusLabel = "Sign-out pending"
                message = "Sign-in was cancelled. Reconnect to finish revoking that session."
                return
            }
            try persist(endpoint: endpoint, account: response)
            account = response; user = response.user; statusLabel = "Connected"; refreshUncertain = false
        } catch { handle(error) }
    }
    func refresh() async {
        guard !isBusy, !refreshUncertain, let endpoint, let existing = account else { return }
        isBusy = true; let token = generation
        defer { isBusy = false }
        do {
            let api = apiFactory(endpoint)
            var needsRotation = existing.session.accessExpiresAt.timeIntervalSinceNow <= 45
            if !needsRotation {
                do {
                    let info = try await api.me(accessToken: existing.session.accessToken)
                    guard info.user.id == existing.user.id, info.session.id == existing.session.id else { throw HomeAccountError.invalidResponse }
                    guard token == generation else { return }
                    user = info.user; statusLabel = "Connected"; message = nil
                } catch HomeAccountError.unauthorized { needsRotation = true }
            }
            if needsRotation {
                guard existing.session.refreshExpiresAt > Date() else { throw HomeAccountError.unauthorized }
                try vault.write(HomeAccountRecord(endpoint: endpoint, account: existing, refreshPending: true), key: "phone-home-session")
                refreshUncertain = true
                let response = try await api.refresh(refreshToken: existing.session.refreshToken)
                try response.validate()
                guard token == generation, response.user.id == existing.user.id else { throw HomeAccountError.invalidResponse }
                try persist(endpoint: endpoint, account: response)
                account = response; user = response.user; statusLabel = "Connected"; message = nil; refreshUncertain = false
            }
        } catch { handle(error) }
    }
    func signOut() async {
        guard !isBusy, let endpoint, let account else { return }
        let pending = account.session.refreshToken
        do {
            let record = HomeAccountRecord(endpoint: endpoint, account: nil, pendingRevocation: pending)
            try vault.write(record, key: "phone-home-session")
            generation = UUID(); self.account = nil; user = nil; pendingRevocation = pending
            await finishRevocation()
        } catch { handle(error) }
    }
    func retryPendingSignOut() async { guard !isBusy else { return }; await finishRevocation() }
    func finishSignOut() async { await retryPendingSignOut() }
    private func finishRevocation() async {
        guard let pending = pendingRevocation, let endpoint else { return }
        isBusy = true; defer { isBusy = false }
        do {
            try await apiFactory(endpoint).logout(refreshToken: pending)
            try vault.remove(key: "phone-home-session")
            pendingRevocation = nil; statusLabel = "Not signed in"; message = nil
        } catch { statusLabel = "Sign-out pending"; message = "Signed out on this iPhone. Reconnect to confirm server revocation." }
    }
    private func persist(endpoint: HomeEndpoint, account: HomeAuthResponse) throws {
        try vault.write(HomeAccountRecord(endpoint: endpoint, account: account, pendingRevocation: nil), key: "phone-home-session")
    }
    private func handle(_ error: Error) {
        message = error.localizedDescription
        if refreshUncertain {
            statusLabel = "Sign in again"; account = nil; user = nil
            message = "The token refresh could not be confirmed. Sign in again instead of retrying an old refresh token."
        } else if error as? HomeAccountError == .unauthorized {
            statusLabel = "Sign in again"; account = nil; user = nil
        } else { statusLabel = account == nil ? "Not connected" : "Offline" }
    }
}
