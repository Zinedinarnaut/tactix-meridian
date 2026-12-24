import SwiftUI

struct PhoneProfilePage: View {
    @Bindable var account: CTOSAccountStore
    var banner: PhoneBannerStore = .shared
    var avatars: PhoneAvatarStore = .shared
    var profile: BrowserProfile?
    var mediaSync: ProfileMediaSyncStore?
    @State private var signOutConfirmation = false
    private var canEditAppearance: Bool { mediaSync?.canEditAppearance(for: account.user?.id) ?? true }
    var body: some View {
        List {
            Section {
                PhoneProfileHeader(title: account.user?.title ?? profile?.name ?? "Your profile", username: account.user?.username,
                                   userID: account.user?.id, banner: banner, avatars: avatars, profile: profile, allowEditing: canEditAppearance)
                    .id(account.user?.id ?? "local")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } footer: {
                if account.user != nil && !canEditAppearance {
                    Text(mediaSync?.message ?? "Connecting to your account appearance…")
                }
            }
            if account.state == .storageLocked {
                Section {
                    Label(account.message ?? CTOSAccountError.storageLocked.localizedDescription, systemImage: "lock.shield")
                    Button("Unlock account") { Task { await account.unlockStoredSession() } }
                }
            } else if account.hasPendingRevocation {
                Section {
                    Text(account.message ?? "You're signed out here. Reconnect to confirm server revocation.")
                    Button("Finish signing out") { Task { await account.finishSignOut() } }.disabled(account.isBusy)
                }
            } else if account.user != nil, account.state != .needsSignIn {
                Section {
                    LabeledContent("Meridian account", value: account.statusLabel)
                    Button("Check connection") { Task { await account.refresh() } }.disabled(account.isBusy)
                    Button("Sign out on this iPhone…", role: .destructive) { signOutConfirmation = true }.disabled(account.isBusy)
                    if let message = account.message { Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                Section("Passkeys and security keys") { CTOSPasskeysPanel(account: account).buttonStyle(.borderless) }
            } else {
                Section { CTOSAccountAuthenticationForm(account: account).padding(.vertical, 8) }
            }
            if let mediaSync, account.user != nil, account.state != .needsSignIn, account.state != .storageLocked, !account.hasPendingRevocation {
                Section {
                    HStack {
                        Label("Picture and banner", systemImage: "person.crop.rectangle")
                        Spacer()
                        if mediaSync.isSyncing { ProgressView().controlSize(.small) }
                    }
                    if let lastSynced = mediaSync.lastSynced {
                        LabeledContent("Last synced") { Text(lastSynced, style: .relative).foregroundStyle(.secondary) }
                    }
                    if let message = mediaSync.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                    Button("Sync profile now", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await mediaSync.syncNow() }
                    }.disabled(mediaSync.isSyncing || !avatars.storageAvailable || !banner.storageAvailable)
                } header: { Text("Profile sync") } footer: {
                    Text("Your picture and banner follow your Meridian account across devices. Browsing sync is a separate choice.")
                }
            }
            if account.pendingCleanupCount > 0 {
                Section("Earlier session cleanup") {
                    Text(account.cleanupMessage ?? "An earlier sign-in still needs server revocation.").font(.caption).foregroundStyle(.secondary)
                    Button("Retry cleanup") { Task { await account.retryPendingCleanup() } }
                }
            }
            if account.endpoint?.isTemporaryTunnel == true {
                Section { Text("Temporary account address. You may need to sign in again when it changes.").font(.caption).foregroundStyle(.secondary) }
            }
            Section { Text("Your Meridian account stays separate from website logins. Choose what to sync in Settings; private browsing stays on this iPhone.").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("Profile").navigationBarTitleDisplayMode(.inline)
            .task { await account.restore() }
            .confirmationDialog("Sign out of Meridian on this iPhone?", isPresented: $signOutConfirmation, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            } message: { Text("Your local browsing data and optional private Home connection stay on this iPhone.") }
    }
}
