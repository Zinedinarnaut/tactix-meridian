import SwiftUI

/// Account state and actions shared by the profile Settings page. Authentication
/// remains owned by HomeAccountStore; these views never handle session tokens.
@MainActor
struct HomeAccountPanel: View {
    @Bindable var account: HomeAccountStore
    let profileID: UUID
    @Environment(\.openWindow) private var openWindow
    @State private var confirmingSignOut = false
    @State private var exportError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if account.state == .storageLocked {
                SettingsSection("Unlock your Home session") {
                    SettingsNote(account.message ?? HomeAccountError.storageLocked.localizedDescription, icon: "lock.shield")
                    HStack(spacing: 9) {
                        if EncryptedVault.shared.isUnlocking { ProgressView().controlSize(.small) }
                        Button(EncryptedVault.shared.isUnlocking ? "Unlocking…" : "Unlock session…") {
                            Task { await account.unlockStoredSession() }
                        }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(account.isBusy || EncryptedVault.shared.isUnlocking)
                    }.padding([.horizontal, .bottom], 14)
                }
            } else if account.hasPendingRevocation {
                SettingsSection("Finish signing out", subtitle: "You are signed out on this Mac.") {
                    SettingsNote(account.message ?? "Connect to Private Home to confirm that this session has been revoked.", icon: "arrow.triangle.2.circlepath")
                    Button("Finish sign-out") { Task { await account.finishSignOut() } }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(account.isBusy)
                        .padding([.horizontal, .bottom], 14)
                }
            } else if account.user == nil || account.state == .needsSignIn {
                SettingsSection(account.user == nil ? "Your household account" : "Sign in again") {
                    SettingsRow("Private Home account", detail: "Connect to your household’s local service.") {
                        Button("Continue…") { openWindow(id: "atlas-home", value: profileID) }
                            .buttonStyle(SettingsActionButtonStyle())
                    }
                }
                if account.user != nil { signOutRow }
            } else {
                SettingsSection(account.user?.title ?? "Private Home") {
                    SettingsRow("Connect your iPhone", detail: "Export the public Home address and certificate identity, then import it in Meridian on your phone.") {
                        Button("Export profile…") {
                            guard let endpoint = account.endpoint else { return }
                            Task {
                                do { try await HomeConnectionExporter.export(endpoint); exportError = nil }
                                catch { exportError = error.localizedDescription }
                            }
                        }.buttonStyle(SettingsActionButtonStyle()).disabled(account.endpoint == nil)
                    }
                    if let exportError { SettingsNote(exportError, icon: "info.circle") }
                    Divider().padding(.horizontal, 14)
                    signOutRow.padding(14)
                }
            }
        }
        .task { await account.restore() }
        .onChange(of: EncryptedVault.shared.state) { _, state in
            if state == .ready { Task { await account.restore(force: true) } }
        }
        .confirmationDialog("Sign out of Private Home?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your local browser data, profile picture and website sign-ins will stay on this Mac.")
        }
    }

    private var signOutRow: some View {
        HStack {
            Text("Your local data stays on this Mac.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer()
            signOutButton.disabled(account.isBusy)
        }
    }
    private var signOutButton: some View {
        Button("Sign out…", role: .destructive) { confirmingSignOut = true }
            .buttonStyle(SettingsActionButtonStyle(destructive: true))
    }
}
