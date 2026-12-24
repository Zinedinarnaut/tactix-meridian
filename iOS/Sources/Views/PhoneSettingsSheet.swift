import SwiftUI

struct PhoneSettingsSheet: View {
    var browser: PhoneBrowserStore
    @Bindable var assistant: AssistantStore
    var account: CTOSAccountStore = .shared
    var sync: BrowserSyncStore = .shared
    var home: PhoneHomeStore = .shared
    var profiles: BrowserProfileStore = .shared
    var banner: PhoneBannerStore = .shared
    var avatars: PhoneAvatarStore = .shared
    var mediaSync: ProfileMediaSyncStore?
    var onSelectProfile: (BrowserProfile) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var clear: ClearAction?
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("searchProvider") private var searchProvider = "Google"
    @AppStorage("restoreTabs") private var restoreTabs = true
    @AppStorage("ctOS.writing.checkSpelling") private var checkSpelling = true
    @AppStorage("ctOS.writing.automaticCorrection") private var automaticCorrection = true
    private enum ClearAction: String { case history = "Clear history", chats = "Delete saved chats", memories = "Forget browser notes" }
    private var blockedHosts: [String] { browser.library.blockedDomains.union(assistant.configuration.disabledContextHosts).sorted() }
    init(browser: PhoneBrowserStore, assistant: AssistantStore, account: CTOSAccountStore = .shared,
         sync: BrowserSyncStore = .shared, home: PhoneHomeStore = .shared, profiles: BrowserProfileStore = .shared,
         banner: PhoneBannerStore? = nil, avatars: PhoneAvatarStore? = nil, mediaSync: ProfileMediaSyncStore? = nil,
         onSelectProfile: @escaping (BrowserProfile) -> Void = { _ in }) {
        self.browser = browser; self.assistant = assistant; self.account = account; self.sync = sync
        self.home = home; self.profiles = profiles; self.banner = banner ?? .shared; self.avatars = avatars ?? .shared; self.mediaSync = mediaSync; self.onSelectProfile = onSelectProfile
        let defaults = browser.defaults
        _appearance = AppStorage(wrappedValue: "system", "appearance", store: defaults)
        _searchProvider = AppStorage(wrappedValue: "Google", "searchProvider", store: defaults)
        _restoreTabs = AppStorage(wrappedValue: true, "restoreTabs", store: defaults)
        _checkSpelling = AppStorage(wrappedValue: true, "ctOS.writing.checkSpelling", store: defaults)
        _automaticCorrection = AppStorage(wrappedValue: true, "ctOS.writing.automaticCorrection", store: defaults)
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { PhoneProfilesPage(profiles: profiles, onSelectProfile: onSelectProfile) } label: {
                        HStack(spacing: 13) {
                            PhoneBrowserProfileMark(profile: profiles.selectedProfile, size: 38)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profiles.selectedProfile.name).font(.headline)
                                Text("Browser profiles").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 5)
                    }
                }
                Section {
                    NavigationLink {
                        PhoneProfilePage(account: account, banner: banner, avatars: avatars, profile: profiles.selectedProfile, mediaSync: mediaSync)
                    } label: {
                        HStack(spacing: 14) {
                            PhoneProfileAvatar(userID: account.user?.id, displayName: account.user?.title ?? profiles.selectedProfile.name,
                                               size: 38, store: avatars, profile: profiles.selectedProfile)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(account.user?.title ?? "Meridian account").font(.headline)
                                Text(account.user.map { "@" + $0.username } ?? "Sign in or create a Meridian account").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 6)
                    }
                } footer: { Text("Your Meridian account works online. You choose what to sync.") }
                BrowserSyncSettingsSection(sync: sync)
                if !profiles.selectedProfile.isLegacyDefault {
                    Section {
                        Text("Enabling sync with a Meridian account shares that account's saved sites and history across its signed-in profiles. Website sign-ins stay separate.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    NavigationLink { PhoneImportPage(browser: browser) } label: { Label("Import browser data", systemImage: "square.and.arrow.down") }
                }
                Section {
                    NavigationLink { PhonePrivateHomePage(home: home) } label: {
                        Label("Private Home connection", systemImage: "house")
                    }
                } footer: { Text("Optional access to your household's private Home service. Online Meridian accounts do not require this connection.") }
                Section("General") {
                    Picker("Theme", selection: $appearance) {
                        Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                    }.pickerStyle(.menu)
                    Picker("Search engine", selection: $searchProvider) {
                        Text("Google").tag("Google"); Text("DuckDuckGo").tag("DuckDuckGo")
                    }.pickerStyle(.menu)
                    Toggle("Reopen previous tabs", isOn: $restoreTabs)
                }
                Section("Memory saver") { PhoneResourceSaverSettings(defaults: browser.defaults) }
                GroqSetupView(assistant: assistant)
                Section {
                    Toggle("Include page context", isOn: $assistant.configuration.pageContextEnabled).disabled(!assistant.storageAvailable)
                    Toggle("Save conversations", isOn: $assistant.configuration.saveConversationHistory).disabled(!assistant.storageAvailable)
                    Toggle("Remember browser notes", isOn: $assistant.configuration.browserMemoriesEnabled).disabled(!assistant.storageAvailable)
                } header: { Text("Assistant privacy") } footer: {
                    Text("Private tabs are excluded. Browser notes stay on this iPhone. Meridian asks before sharing an excerpt with Groq each time.")
                }
                Section("Writing") {
                    Toggle("Check spelling", isOn: $checkSpelling)
                    Toggle("Correct spelling automatically", isOn: $automaticCorrection).disabled(!checkSpelling)
                }
                if !blockedHosts.isEmpty {
                    Section("Page context disabled") {
                        ForEach(blockedHosts, id: \.self) { host in
                            HStack {
                                Text(host).font(.subheadline)
                                Spacer()
                                Button("Allow") { browser.library.setVisibility(host: host, allowed: true); assistant.setPageVisibility(true, for: host) }
                            }
                        }
                    }
                }
                Section {
                    Label(browser.library.storageAvailable ? "Encrypted browsing data" : "Local storage locked", systemImage: "lock.shield")
                    Text("Bookmarks, history, tabs, chats and notes use AES-256-GCM. The key is stored in this iPhone's Keychain. Website storage and downloads are managed separately.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !browser.library.storageAvailable {
                        Button("Unlock saved data") {
                            Task {
                                do { try await browser.unlockSavedData(); assistant.reloadConfiguration() }
                                catch { browser.error = error.localizedDescription }
                            }
                        }
                    }
                    Button("Clear history…", role: .destructive) { clear = .history }.disabled(!browser.library.storageAvailable)
                    Button("Delete saved chats…", role: .destructive) { clear = .chats }.disabled(!assistant.storageAvailable)
                    Button("Forget browser notes…", role: .destructive) { clear = .memories }.disabled(!assistant.storageAvailable)
                } header: { Text("Local data") }
                Section {
                    LabeledContent("TACTIX Meridian", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                } footer: {
                    PublisherCredit().frame(maxWidth: .infinity).padding(.top, 12)
                }
            }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
                .confirmationDialog(clear?.rawValue ?? "Clear saved data", isPresented: Binding(get: { clear != nil }, set: { if !$0 { clear = nil } }), titleVisibility: .visible) {
                    if let action = clear {
                        Button(action.rawValue, role: .destructive) {
                            switch action {
                            case .history: browser.library.clearHistory()
                            case .chats: assistant.clearConversationHistory()
                            case .memories: assistant.clearMemories()
                            }
                            clear = nil
                        }
                    }
                } message: { Text("This removes the selected saved data from this iPhone.") }
                .task { await account.restore(); assistant.reloadConfiguration() }
        }
    }
}

// Preferences are shared with the core's inactive-tab cleanup policy.
private struct PhoneResourceSaverSettings: View {
    @AppStorage(PhoneResourceSaverPreferences.enabledKey) private var enabled = true
    @AppStorage(PhoneResourceSaverPreferences.inactiveMinutesKey) private var minutes = PhoneResourceSaverPreferences.defaultMinutes
    init(defaults: UserDefaults) {
        _enabled = AppStorage(wrappedValue: true, PhoneResourceSaverPreferences.enabledKey, store: defaults)
        _minutes = AppStorage(wrappedValue: PhoneResourceSaverPreferences.defaultMinutes, PhoneResourceSaverPreferences.inactiveMinutesKey, store: defaults)
    }
    var body: some View {
        Toggle("Sleep inactive tabs", isOn: $enabled)
        Picker("After", selection: $minutes) {
            ForEach(PhoneResourceSaverPreferences.minuteOptions, id: \.self) { Text("\($0) minutes").tag($0) }
        }.pickerStyle(.menu).disabled(!enabled)
        Text("Sleeping tabs keep their address and reload when opened. Private tabs stay in memory only.").font(.caption).foregroundStyle(.secondary)
    }
}
