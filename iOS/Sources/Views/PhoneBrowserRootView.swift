import SwiftUI

struct PhoneBrowserRootView: View {
    @Bindable var browser: PhoneBrowserStore
    var assistant: AssistantStore
    var account: CTOSAccountStore = .shared
    var sync: BrowserSyncStore = .shared
    var home: PhoneHomeStore = .shared
    var profiles: BrowserProfileStore = .shared
    var banner: PhoneBannerStore
    var avatars: PhoneAvatarStore
    var mediaSync: ProfileMediaSyncStore?
    var onSelectProfile: (BrowserProfile) -> Void = { _ in }
    @State private var address = ""
    @State private var addressFocused = false
    @State private var sheet: Destination?
    @State private var initialPrompt: String?
    @State private var bottomBarHidden = false
    @State private var keyboardVisible = false
    @State private var toolbarResetID = UUID()
    @State private var profileMenuOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = "system"
    private enum Destination: String, Identifiable {
        case tabs, library, settings, assistant, syncedTabs, profile
        var id: String { rawValue }
    }
    init(browser: PhoneBrowserStore, assistant: AssistantStore, account: CTOSAccountStore = .shared,
         sync: BrowserSyncStore = .shared, home: PhoneHomeStore = .shared, profiles: BrowserProfileStore = .shared, banner: PhoneBannerStore? = nil, avatars: PhoneAvatarStore? = nil, mediaSync: ProfileMediaSyncStore? = nil,
         onSelectProfile: @escaping (BrowserProfile) -> Void = { _ in }) {
        self.browser = browser; self.assistant = assistant; self.account = account; self.sync = sync
        self.home = home; self.profiles = profiles; self.onSelectProfile = onSelectProfile
        self.banner = banner ?? PhoneBannerStore(vault: .shared)
        self.avatars = avatars ?? .shared
        self.mediaSync = mediaSync
        _appearance = AppStorage(wrappedValue: "system", "appearance", store: browser.defaults)
    }
    var body: some View {
        VStack(spacing: 0) {
            PhoneAddressBar(text: $address, focused: $addressFocused, isPrivate: browser.isPrivate,
                isHome: browser.selectedTab.isHome, isLoading: browser.selectedTab.isLoading,
                submit: navigate, cancel: cancelEditing, reload: browser.reloadOrStop,
                showAssistant: { initialPrompt = nil; sheet = .assistant }) {
                    PhoneBrowserMenu(browser: browser, assistant: assistant, profile: profiles.selectedProfile,
                        avatars: avatars, banner: banner, userID: account.user?.id, displayName: account.user?.title,
                        profileVisible: sheet == nil, showProfile: { sheet = .profile },
                        showLibrary: { sheet = .library }, showSettings: { sheet = .settings },
                        showSyncedTabs: { sheet = .syncedTabs }, onPresentationChange: { profileMenuOpen = $0 })
                }
            if !browser.library.storageAvailable { storageNotice }
            if let error = browser.error { errorNotice(error) }
            ZStack(alignment: .top) {
                ZStack {
                    page(for: browser.selectedTab)
                        .id(browser.selection)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.985)), removal: .opacity))
                }
                .animation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion), value: browser.selection)
                .id(browser.isPrivate).transition(.identity)
                .ignoresSafeArea(.container, edges: bottomBarVisible ? [] : .bottom)
                if addressFocused {
                    PhoneAddressSuggestions(browser: browser, query: address, open: navigate,
                        find: { query in cancelEditing(); Task { await browser.presentFindOnPage(query: query) } })
                }
                if !addressFocused {
                    PhoneLoadingProgress(progress: browser.selectedTab.progress, isLoading: browser.selectedTab.isLoading,
                                         hasError: browser.selectedTab.error != nil)
                        .id(browser.selection)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                if bottomBarVisible {
                    PhoneBottomBar(browser: browser, showLibrary: { sheet = .library }, showTabs: { sheet = .tabs })
                        .allowsHitTesting(!bottomBarHidden)
                        .accessibilityHidden(bottomBarHidden)
                        .transition(reduceMotion || addressFocused ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }.animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: addressFocused)
        }
        .background(PhoneTheme.canvas)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .sheet(item: $sheet, onDismiss: { initialPrompt = nil }) { destination in
            switch destination {
            case .tabs: PhoneTabsSheet(browser: browser)
            case .library: PhoneLibrarySheet(browser: browser)
            case .settings: PhoneSettingsSheet(browser: browser, assistant: assistant, account: account, sync: sync, home: home, profiles: profiles, banner: banner, avatars: avatars, mediaSync: mediaSync, onSelectProfile: selectProfile)
            case .assistant: PhoneAssistantSheet(browser: browser, assistant: assistant, initialPrompt: initialPrompt)
            case .profile:
                NavigationStack {
                    PhoneProfilePage(account: account, banner: banner, avatars: avatars, profile: profiles.selectedProfile, mediaSync: mediaSync)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { sheet = nil } } }
                }
            case .syncedTabs:
                if browser.isPrivate {
                    NavigationStack {
                        ContentUnavailableView("Private Browsing", systemImage: "eye.slash", description: Text("Synced tabs are outside this private space."))
                            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { sheet = nil } } }
                    }
                } else {
                    SyncedTabsView(sync: sync) { url in
                        guard !browser.isPrivate, let value = URL(string: url), MarkdownInline.safeLink(value) != nil else { return }
                        sheet = nil; browser.newTab(url: url)
                    }
                }
            }
        }
        .onAppear { syncAddress() }
        .onChange(of: browser.selection) { restoreBottomBar(); addressFocused = false; syncAddress() }
        .onChange(of: browser.selectedTab.url) { restoreBottomBar(); if !addressFocused { syncAddress() } }
        .onChange(of: browser.selectedTab.error) { restoreBottomBar() }
        .onChange(of: browser.isPrivate) { restoreBottomBar(); addressFocused = false; initialPrompt = nil; syncAddress() }
        .onChange(of: addressFocused) { keyboardVisible = false; restoreBottomBar() }
        .onChange(of: sheet) { keyboardVisible = false; restoreBottomBar() }
        .onChange(of: profileMenuOpen) { keyboardVisible = false; restoreBottomBar() }
        .onChange(of: voiceOverEnabled) { restoreBottomBar() }
        .onChange(of: scenePhase) { restoreBottomBar() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            // Only the webpage keyboard controls scroll chrome. A modal or address
            // editor's hardware-keyboard accessory must not leave this flag stuck on.
            guard sheet == nil, !addressFocused, !profileMenuOpen,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
                keyboardVisible = false; return
            }
            let screen = browser.selectedTab.webView?.window?.screen.bounds ?? UIScreen.main.bounds
            keyboardVisible = frame.intersection(screen).height > 1
            restoreBottomBar()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false; restoreBottomBar()
        }
    }
    private var allowsToolbarHiding: Bool { !keyboardVisible && !voiceOverEnabled && scenePhase == .active }
    private var bottomBarVisible: Bool {
        !addressFocused && (!bottomBarHidden || browser.selectedTab.isHome || browser.selectedTab.error != nil || !allowsToolbarHiding)
    }
    @ViewBuilder private func page(for tab: PhoneBrowserTab) -> some View {
        Group {
        if tab.isHome {
            PhoneHomeView(browser: browser, focusAddress: { address = ""; addressFocused = true }) { prompt in
                initialPrompt = prompt; sheet = .assistant
            }
        } else {
            ZStack {
                PhoneWebSurface(browser: browser, tab: tab, isVisible: tab.id == browser.selection && sheet == nil && !profileMenuOpen && !addressFocused && scenePhase == .active,
                    allowsToolbarHiding: allowsToolbarHiding, toolbarResetID: toolbarResetID,
                    onToolbarVisibilityChange: { [resetID = toolbarResetID] hidden in
                        guard resetID == toolbarResetID else { return }
                        setBottomBarHidden(hidden)
                    })
                if let error = tab.error {
                    ContentUnavailableView {
                        Label("Couldn't open this page", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: { Button("Try again") { browser.reloadOrStop() } }
                        .background(PhoneTheme.canvas)
                }
            }
        }
        }
        .allowsHitTesting(tab.id == browser.selection)
        .accessibilityHidden(tab.id != browser.selection)
    }
    private func setBottomBarHidden(_ hidden: Bool) {
        guard sheet == nil, !addressFocused, allowsToolbarHiding, !browser.selectedTab.isHome,
              browser.selectedTab.error == nil, bottomBarHidden != hidden else { return }
        withAnimation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion)) { bottomBarHidden = hidden }
    }
    private func restoreBottomBar() {
        let transaction = Transaction(animation: nil)
        withTransaction(transaction) { bottomBarHidden = false; toolbarResetID = UUID() }
    }
    private var storageNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
            Text(browser.library.storageError ?? "Unlock your iPhone to access saved browsing data.").font(.caption)
            Spacer(minLength: 0)
            Button("Unlock") {
                Task {
                    do { try await browser.unlockSavedData(); assistant.reloadConfiguration() }
                    catch { browser.error = error.localizedDescription }
                }
            }.font(.caption.bold())
        }.padding(12).background(PhoneTheme.surface)
    }
    private func errorNotice(_ error: String) -> some View {
        HStack {
            Text(error).font(.caption).textSelection(.enabled)
            Spacer()
            Button { withAnimation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion)) { browser.error = nil } } label: {
                Image(systemName: "xmark").frame(width: 32, height: 32)
            }.accessibilityLabel("Dismiss error")
        }.padding(.leading, 14).padding(.trailing, 6).background(PhoneTheme.surface)
    }
    private func navigate(_ value: String) { browser.navigate(value); addressFocused = false; syncAddress() }
    private func selectProfile(_ profile: BrowserProfile) { addressFocused = false; initialPrompt = nil; sheet = nil; onSelectProfile(profile) }
    private func cancelEditing() { addressFocused = false; syncAddress() }
    private func syncAddress() { address = browser.selectedTab.url }
}
