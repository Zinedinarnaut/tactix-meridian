import SwiftUI

@MainActor
struct ProfileSettingsPage: View {
    let account: CTOSAccountStore
    let assistant: AssistantStore
    let resources: BrowserProfileResources
    let openAccount: () -> Void

    var body: some View {
        let userID = account.user?.id
        let unlocked = resources.vault.state == .ready
        VStack(alignment: .leading, spacing: 0) {
            ProfileIdentityCard(user: account.user, profile: resources.profile,
                avatars: resources.avatars, banners: resources.banners,
                canEdit: unlocked && resources.mediaSync.canEditAppearance(for: userID),
                openAccount: openAccount)
                .id(userID)
            Rectangle().fill(AtlasTheme.line).frame(height: 1)
            ProfileActivityView(library: resources.library, assistant: assistant, unlocked: unlocked)
                .padding(.horizontal, 28).padding(.top, 23).padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task(id: ProfileImageLoadIdentity(userID: userID, storageAvailable: unlocked)) {
            guard unlocked else { return }
            await resources.avatars.load(for: userID)
            await resources.banners.load(for: userID)
        }
    }

    private struct ProfileImageLoadIdentity: Hashable {
        let userID: String?
        let storageAvailable: Bool
    }
}

@MainActor
struct AtlasAccountSettingsPage: View {
    let account: CTOSAccountStore
    let resources: BrowserProfileResources

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            CTOSAccountPanel(account: account, profileID: resources.profileID)
            if account.user != nil {
                BrowserSyncSettingsSection(sync: resources.sync)
            }
        }
    }
}
