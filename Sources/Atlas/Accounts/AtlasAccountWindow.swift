#if os(macOS)
import SwiftUI

/// A window is keyed by the profile that opened it. Changing the frontmost
/// browser or the profile selected in Settings must never redirect credentials.
@MainActor
struct AtlasAccountWindow: View {
    let profileID: UUID?
    var privateHome = false
    @Environment(\.dismiss) private var dismiss
    @State private var resources: BrowserProfileResources?
    @State private var failure: String?

    var body: some View {
        Group {
            if let resources {
                AccountPage(resources: resources, privateHome: privateHome)
                    .defaultAppStorage(resources.profile.defaults)
                    .id(resources.profileID)
            } else if let failure {
                VStack(spacing: 14) {
                    Label(failure, systemImage: "lock.shield")
                        .multilineTextAlignment(.center)
                    Button("Try again") { Task { await prepare() } }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                }.padding(32)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(minWidth: 416, maxWidth: .infinity, minHeight: 470, maxHeight: .infinity)
        .background(AtlasTheme.canvas.ignoresSafeArea())
        .onExitCommand { dismiss() }
        .task(id: profileID) { await prepare() }
    }

    private func prepare() async {
        failure = nil
        resources = nil
        do {
            try await EncryptedVault.shared.unlock()
            let registry = BrowserProfileStore.shared
            if !registry.isLoaded { registry.reload() }
            guard registry.isLoaded, let profile = registry.profile(for: profileID ?? registry.selectedProfileID) else {
                throw BrowserProfileError.missingProfile
            }
            let target = BrowserProfileResources.resources(for: profile)
            try await target.vault.unlock()
            try Task.checkCancellation()
            if privateHome {
                await target.home.restore(force: target.home.state == .storageLocked)
                if target.home.user == nil && !target.home.hasPendingRevocation && target.home.state != .storageLocked {
                    await target.home.prepareSignIn()
                }
            } else {
                await target.account.restore(force: target.account.state == .storageLocked)
                if target.account.hasPendingRevocation { await target.account.finishSignOut() }
            }
            try Task.checkCancellation()
            resources = target
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }
}

@MainActor
private struct AccountPage: View {
    let resources: BrowserProfileResources
    let privateHome: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "light"

    private var hasAccount: Bool {
        if privateHome { return resources.home.canUseHomeFeatures }
        return resources.account.user != nil
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 8) {
                        AtlasBrandMark(size: 30)
                        Text(privateHome ? "Private Home" : "TACTIX Meridian")
                            .font(.system(size: 21, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
                        Spacer(minLength: 15)
                        Label(resources.profile.name, systemImage: resources.profile.icon)
                            .font(.system(size: 12, weight: .medium)).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(resources.profile.accent.color.opacity(0.12), in: Capsule())
                    }
                    if !hasAccount {
                        if privateHome {
                            if resources.home.hasPendingRevocation || resources.home.state == .storageLocked {
                                HomeAccountPanel(account: resources.home, profileID: resources.profileID)
                            } else {
                                HomeAuthenticationPage(account: resources.home)
                            }
                        } else if resources.account.hasPendingRevocation || resources.account.state == .storageLocked {
                            CTOSAccountPanel(account: resources.account, profileID: resources.profileID)
                        } else {
                            CTOSAccountAuthenticationForm(account: resources.account)
                        }
                    }
                }
                .frame(maxWidth: 388)
                .padding(.horizontal, 32).padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(alignment: .top) {
            LinearGradient(colors: [resources.profile.accent.color.opacity(0.12), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 190).ignoresSafeArea()
        }
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .onChange(of: hasAccount, initial: true) { _, complete in
            if complete {
                if !privateHome {
                    resources.sync.scheduleSync()
                    resources.mediaSync.scheduleSync()
                }
                dismiss()
            }
        }
    }
}
#endif
