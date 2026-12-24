#if os(macOS)
import SwiftUI

@MainActor struct CTOSAccountPanel: View {
    @Bindable var account: CTOSAccountStore
    let profileID: UUID
    @State private var confirmingSignOut = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if account.state == .storageLocked {
                SettingsSection("Unlock your account") {
                    SettingsNote(account.message ?? CTOSAccountError.storageLocked.localizedDescription, icon: "lock.shield")
                    Button("Unlock account…") { Task { await account.unlockStoredSession() } }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true)).padding(14)
                }
            } else if account.hasPendingRevocation {
                SettingsSection("Finish signing out") {
                    SettingsNote("Reconnect to finish signing out before using another account.", icon: "wifi.exclamationmark")
                    Button("Retry sign-out") { Task { await account.finishSignOut() } }
                        .buttonStyle(SettingsActionButtonStyle()).disabled(account.isBusy).padding(14)
                }
            } else if account.user == nil || account.state == .needsSignIn {
                SettingsSection("Account") {
                    SettingsRow("Sign in or create an account", detail: "Keep your bookmarks, history and tabs together across devices.") {
                        Button("Continue…") { openWindow(id: "atlas-account", value: profileID) }
                            .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    }
                }
            } else {
                SettingsSection("Passkeys and security keys") { CTOSPasskeysPanel(account: account).padding(14) }
                SettingsSection("Account") {
                    SettingsRow("Sign out on this Mac", detail: "Your local tabs and browsing data will stay here.") {
                        Button("Sign out…", role: .destructive) { confirmingSignOut = true }
                            .buttonStyle(SettingsActionButtonStyle(destructive: true)).disabled(account.isBusy)
                    }
                }
            }
        }
        .task { await account.restore() }
        .confirmationDialog("Sign out of TACTIX Meridian on this Mac?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await account.signOut() } }
        } message: { Text("Your local browsing data, profile picture and private Home connection stay on this Mac.") }
    }
}
#endif
