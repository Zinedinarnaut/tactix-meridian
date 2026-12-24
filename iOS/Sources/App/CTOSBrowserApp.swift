import SwiftUI

@main @MainActor struct CTOSBrowserApp: App {
    @State private var resources = BrowserProfileResources.resources(for: .legacy)
    @State private var unlocking = false
    @State private var openingProfile: String?
    @State private var selectionGeneration = UUID()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            PhoneBrowserRootView(browser: resources.phoneBrowser, assistant: resources.assistant,
                                 account: resources.account, sync: resources.sync, home: resources.home,
                                 profiles: .shared, banner: resources.phoneBanner, avatars: resources.phoneAvatar, mediaSync: resources.mediaSync, onSelectProfile: { profile in Task { await select(profile) } })
                .id(resources.profileID)
                .defaultAppStorage(resources.profile.defaults)
                .overlay(alignment: .top) {
                    if let openingProfile { HStack(spacing: 8) { ProgressView(); Text("Opening " + openingProfile + "…").font(.callout) }.padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 56).allowsHitTesting(false) }
                }
                .overlay {
                    if resources.phoneBrowser.isPrivate && scenePhase != .active {
                        Color(uiColor: .systemBackground).ignoresSafeArea().overlay { Label("Private browsing", systemImage: "eye.slash").foregroundStyle(.secondary) }
                    }
                }
                .task { await unlock() }
                .onChange(of: scenePhase) { _, phase in
                    for cached in BrowserProfileResources.allCached {
                        cached.phoneBrowser.setAppActive(phase == .active && cached.profileID == resources.profileID)
                        if phase != .active { cached.assistant.cancel(); cached.sync.stop(); cached.mediaSync.stop() }
                    }
                    if phase == .active { Task { await unlock() } }
                }
                .onChange(of: resources.account.user?.id) { _, _ in resources.sync.accountChanged(); resources.mediaSync.accountChanged() }
        }
    }
    private func unlock() async {
        guard !unlocking else { return }
        unlocking = true; defer { unlocking = false }
        do {
            try await EncryptedVault.shared.unlock()
            BrowserProfileStore.shared.reload()
            guard BrowserProfileStore.shared.isLoaded else { throw BrowserProfileError.storageLocked }
            await select(BrowserProfileStore.shared.selectedProfile)
        } catch { resources.phoneBrowser.error = error.localizedDescription }
    }
    private func select(_ profile: BrowserProfile) async {
        let generation = UUID(); selectionGeneration = generation; openingProfile = profile.name
        defer { if selectionGeneration == generation { openingProfile = nil } }
        do {
            let next = BrowserProfileResources.resources(for: profile)
            try await next.unlockLocalData()
            guard generation == selectionGeneration else { return }
            try BrowserProfileStore.shared.select(profile.id)
            for cached in BrowserProfileResources.allCached {
                cached.phoneBrowser.setProfileActive(cached.profileID == profile.id)
                cached.phoneBrowser.setAppActive(scenePhase == .active && cached.profileID == profile.id)
                if cached.profileID != profile.id { cached.assistant.cancel(); cached.sync.stop(); cached.mediaSync.stop() }
            }
            resources = next
            await next.account.restore()
            guard generation == selectionGeneration else { return }
            next.sync.start(); next.mediaSync.start(); await next.home.restore()
        } catch { resources.phoneBrowser.error = error.localizedDescription }
    }
}
