import AuthenticationServices
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A short-lived owner for the system browser session, not a website WebView.
/// The callback is resumed exactly once, including cancellation and start errors.
@MainActor final class GoogleSystemAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var anchor: ASPresentationAnchor?
    func authenticate(url: URL) async throws -> URL {
        guard session == nil else { throw GoogleAuthError.unavailable }
        try Task.checkCancellation()
        #if os(macOS)
        anchor = NSApp.keyWindow ?? NSApp.mainWindow
        #else
        anchor = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows).first(where: \.isKeyWindow)
        #endif
        guard anchor != nil else { throw GoogleAuthError.unavailable }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "atlas-auth") { [weak self] callback, error in
                    Task { @MainActor in
                        guard let self else { return }
                        if let callback { self.finish(.success(callback)) }
                        else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { self.finish(.failure(GoogleAuthError.canceled)) }
                        else { self.finish(.failure(GoogleAuthError.unavailable)) }
                    }
                }
                session.presentationContextProvider = self
                // Profile switches must not silently reuse another system identity.
                session.prefersEphemeralWebBrowserSession = true
                self.session = session
                if Task.isCancelled { self.cancel() }
                else if !session.start() { self.finish(.failure(GoogleAuthError.unavailable)) }
            }
        } onCancel: { Task { @MainActor in self.cancel() } }
    }
    func cancel() { session?.cancel(); finish(.failure(CancellationError())) }
    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation; continuation = nil; session = nil; anchor = nil
        pending?.resume(with: result)
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // start() is called only with a live window; retained until completion.
        anchor!
    }
}

@MainActor @Observable final class GoogleAccountCoordinator {
    private(set) var configured = false
    private(set) var hasChecked = false
    private(set) var isBusy = false
    private(set) var message: String?
    @ObservationIgnored private let system = GoogleSystemAuthentication()
    @ObservationIgnored private var generation = UUID()
    func check(account: CTOSAccountStore) async {
        guard let endpoint = account.endpoint else { configured = false; hasChecked = true; return }
        do { configured = try await GoogleAuthClient(endpoint: endpoint).isConfigured(); message = nil }
        catch is CancellationError { return }
        catch { configured = false; message = error.localizedDescription }
        hasChecked = true
    }
    func signIn(account: CTOSAccountStore, linking: Bool) async {
        guard !isBusy, configured, let endpoint = account.endpoint else { return }
        let expectedUserID = account.user?.id
        guard !linking || expectedUserID != nil else { message = "Sign in to TACTIX Meridian before linking Google."; return }
        let context = account.authenticationContext
        let run = UUID(); generation = run; isBusy = true; message = nil
        defer { if generation == run { isBusy = false } }
        do {
            let proof = try GoogleAuthProof()
            let api = GoogleAuthClient(endpoint: endpoint)
            let authorization: URL
            if linking { authorization = try await account.withAuthenticatedSession { _, bearer in try await api.start(proof: proof, linking: true, bearer: bearer) } }
            else { authorization = try await api.start(proof: proof, linking: false) }
            try Task.checkCancellation()
            guard generation == run, account.authenticationContext == context else { throw CancellationError() }
            let callback = try await system.authenticate(url: authorization)
            try Task.checkCancellation()
            guard generation == run, account.authenticationContext == context else { throw CancellationError() }
            let ticket = try proof.ticket(from: callback)
            if linking {
                try await account.withAuthenticatedSession { _, bearer in
                    let response = try await api.exchange(ticket: ticket, proof: proof, bearer: bearer)
                    // Accept inside the operation: even a principal switch during
                    // HTTP must enqueue cleanup before the outer guard can throw.
                    try await account.acceptExternalAuthentication(response, context: context, expectedUserID: expectedUserID)
                }
            } else {
                let response = try await api.exchange(ticket: ticket, proof: proof)
                // The guarded store also revokes canceled/stale successful sessions.
                try await account.acceptExternalAuthentication(response, context: context, expectedUserID: expectedUserID)
            }
            if generation == run { message = linking ? "Google account linked." : "Signed in with Google." }
        } catch is CancellationError { }
        catch { if generation == run { message = error.localizedDescription } }
    }
    func cancel() { generation = UUID(); isBusy = false; system.cancel() }
}

/// Drop-in native component shared by Mac and iPhone authentication/profile UI.
/// No client ID, client secret, Google token or website cookie enters SwiftUI.
struct GoogleAccountPanel: View {
    let account: CTOSAccountStore
    var linking = false
    @State private var coordinator = GoogleAccountCoordinator()
    @State private var operation: Task<Void, Never>?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                operation = Task { await coordinator.signIn(account: account, linking: linking) }
            } label: {
                HStack(spacing: 9) {
                    if coordinator.isBusy { ProgressView().controlSize(.small) }
                    Image(systemName: "person.crop.circle.badge.checkmark")
                    Text(linking ? "Link Google account" : "Sign in with Google")
                }
            }
            .disabled(!coordinator.configured || coordinator.isBusy || account.isBusy || account.hasPendingRevocation || (linking && !account.isAuthenticated))
            .accessibilityHint("Opens Google's sign-in in the system authentication window")
            if let message = coordinator.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            else if coordinator.hasChecked && !coordinator.configured {
                Text(GoogleAuthError.notConfigured.localizedDescription).font(.caption).foregroundStyle(.secondary)
            } else if !coordinator.hasChecked { Text("Checking Google sign-in availability…").font(.caption).foregroundStyle(.secondary) }
            if coordinator.isBusy { Button("Cancel") { operation?.cancel(); coordinator.cancel() }.font(.caption) }
        }
        .task(id: account.endpoint?.origin) { await coordinator.check(account: account) }
        .onDisappear { operation?.cancel(); coordinator.cancel() }
    }
}
