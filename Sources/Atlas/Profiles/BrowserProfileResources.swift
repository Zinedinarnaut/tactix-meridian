import Foundation
import Observation

/// Stores are cached for the lifetime of the app. Switching profiles does not
/// discard another profile's edited webpages or copy its saved account state.
@MainActor @Observable final class BrowserProfileResources {
    @ObservationIgnored private static var cached: [UUID: BrowserProfileResources] = [:]
    let profileID: UUID
    let vault: EncryptedVault
    let account: CTOSAccountStore
    let assistant: AssistantStore
    let sync: BrowserSyncStore
    let mediaSync: ProfileMediaSyncStore
    #if os(macOS)
    let library: LibraryStore
    @ObservationIgnored lazy var dotCloud = DotCloudStore(account: account, vault: vault, enableEvents: true)
    @ObservationIgnored lazy var dot = DotStore(vault: vault, receiptCloud: dotCloud)
    @ObservationIgnored lazy var whiteboards = BoardLibrary(vault: vault)
    @ObservationIgnored lazy var corkboards = BoardLibrary(vault: vault, mode: .corkboard)
    @ObservationIgnored lazy var mindMaps = BoardLibrary(vault: vault, mode: .mindMap)
    @ObservationIgnored lazy var notebook = AtlasNotebookStore(vault: vault)
    @ObservationIgnored lazy var focusTimer = AtlasFocusTimer()
    @ObservationIgnored lazy var clipboard = AtlasClipboardStore(vault: vault, defaults: profile.defaults)

    func flushDesk() {
        whiteboards.flush(); corkboards.flush(); mindMaps.flush(); notebook.flush()
    }
    var deskHasUnsavedChanges: Bool {
        whiteboards.hasUnsavedChanges || corkboards.hasUnsavedChanges ||
            mindMaps.hasUnsavedChanges || notebook.hasUnsavedChanges
    }
    let home: HomeAccountStore
    let avatars: ProfileAvatarStore
    let banners: ProfileBannerStore
    #else
    let library: PhoneLibraryStore
    let home: PhoneHomeStore
    let phoneBanner: PhoneBannerStore
    let phoneAvatar: PhoneAvatarStore
    @ObservationIgnored lazy var phoneBrowser = PhoneBrowserStore(profileID: profileID == BrowserProfile.legacyID ? nil : profileID, library: library, defaults: profile.defaults)
    #endif

    static func resources(for profile: BrowserProfile) -> BrowserProfileResources {
        if let saved = cached[profile.id] { return saved }
        let value = BrowserProfileResources(profile: profile); cached[profile.id] = value; return value
    }
    static var allCached: [BrowserProfileResources] { Array(cached.values) }
    var profile: BrowserProfile { BrowserProfileStore.shared.profile(for: profileID) ?? .legacy }

    private init(profile: BrowserProfile) {
        profileID = profile.id
        vault = profile.isLegacyDefault ? .shared : EncryptedVault.shared.scopedProfile(profile.id)
        let defaults = profile.defaults
        #if os(iOS)
        if !profile.isLegacyDefault, defaults.object(forKey: "Atlas.sync.enabled") == nil { defaults.set(false, forKey: "Atlas.sync.enabled") }
        #endif
        account = profile.isLegacyDefault ? .shared : CTOSAccountStore(vault: vault)
        assistant = AssistantStore(defaults: defaults, vault: vault)
        #if os(macOS)
        library = profile.isLegacyDefault ? .shared : LibraryStore(directory: vault.directory, vault: vault)
        home = profile.isLegacyDefault ? .shared : HomeAccountStore(vault: vault)
        avatars = profile.isLegacyDefault ? .shared : ProfileAvatarStore(vault: vault)
        banners = ProfileBannerStore(vault: vault)
        mediaSync = ProfileMediaSyncStore(account: account, vault: vault, library: MacProfileMediaAdapter(avatars: avatars, banners: banners))
        sync = profile.isLegacyDefault ? .shared : BrowserSyncStore(account: account, vault: vault, library: MacBrowserSyncAdapter(library: library), defaults: defaults)
        #else
        library = PhoneLibraryStore(vault: vault)
        home = profile.isLegacyDefault ? .shared : PhoneHomeStore(vault: vault)
        phoneBanner = PhoneBannerStore(vault: vault)
        phoneAvatar = PhoneAvatarStore(vault: vault)
        mediaSync = ProfileMediaSyncStore(account: account, vault: vault, library: PhoneProfileMediaAdapter(avatars: phoneAvatar, banners: phoneBanner))
        sync = profile.isLegacyDefault ? .shared : BrowserSyncStore(account: account, vault: vault, library: PhoneBrowserSyncAdapter(library: library), defaults: defaults)
        sync.attach(PhoneBrowserSyncAdapter(library: library))
        #endif
        #if os(macOS)
        avatars.decorations.connect(account: account)
        #else
        phoneAvatar.decorations.connect(account: account)
        #endif
    }
    func unlockLocalData() async throws {
        try await vault.unlock()
        library.reload(); assistant.reloadConfiguration()
        #if os(iOS)
        phoneBrowser.reloadEncryptedData()
        #endif
    }
    func unlock() async throws {
        try await unlockLocalData()
        await account.restore()
    }
}
