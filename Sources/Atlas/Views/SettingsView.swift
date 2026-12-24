import AppKit
import SwiftUI

@MainActor
struct AtlasSettingsView: View {
    @Bindable var assistant: AssistantStore
    @Binding var category: SettingsCategory
    @State private var confirmBrowsing = false
    @State private var confirmChats = false
    @State private var confirmMemories = false
    let resources: BrowserProfileResources
    let browser: BrowserStore
    private var account: CTOSAccountStore { resources.account }
    @AppStorage("appearance") private var appearance = "light"
    @AppStorage("searchProvider") private var searchProvider = SearchProvider.google.rawValue
    @AppStorage("Atlas.hardwareAcceleration", store: .standard) private var hardwareAcceleration = true
    @AppStorage(AtlasMesh.preference, store: .standard) private var useMesh = false
    @AppStorage("restoreTabs") private var restoreTabs = true
    @AppStorage("Atlas.tabs.vertical") private var verticalTabs = false
    @AppStorage("Atlas.bookmarksBar") private var bookmarksBar = false
    @AppStorage(ResourceSaverPreferences.enabledKey) private var resourceSaverEnabled = true
    @AppStorage(ResourceSaverPreferences.inactiveMinutesKey) private var inactiveMinutes = 15
    @AppStorage(WritingPreferences.checkSpellingKey) private var checkSpelling = true
    @AppStorage(WritingPreferences.automaticCorrectionKey) private var automaticCorrection = true
    private var library: LibraryStore { resources.library }
    private var blockedDomains: [String] { library.blockedDomains.union(assistant.configuration.disabledContextHosts).sorted() }
    init(assistant: AssistantStore, resources: BrowserProfileResources, category: Binding<SettingsCategory>, browser: BrowserStore) {
        self.browser = browser
        _category = category
        self.assistant = assistant; self.resources = resources
        let defaults = resources.profile.defaults
        _appearance = AppStorage(wrappedValue: "light", "appearance", store: defaults)
        _searchProvider = AppStorage(wrappedValue: SearchProvider.google.rawValue, "searchProvider", store: defaults)
        _restoreTabs = AppStorage(wrappedValue: true, "restoreTabs", store: defaults)
        _verticalTabs = AppStorage(wrappedValue: false, "Atlas.tabs.vertical", store: defaults)
        _bookmarksBar = AppStorage(wrappedValue: false, "Atlas.bookmarksBar", store: defaults)
        _resourceSaverEnabled = AppStorage(wrappedValue: true, ResourceSaverPreferences.enabledKey, store: defaults)
        _inactiveMinutes = AppStorage(wrappedValue: 15, ResourceSaverPreferences.inactiveMinutesKey, store: defaults)
        _checkSpelling = AppStorage(wrappedValue: true, WritingPreferences.checkSpellingKey, store: defaults)
        _automaticCorrection = AppStorage(wrappedValue: true, WritingPreferences.automaticCorrectionKey, store: defaults)
    }

    var body: some View {
        GeometryReader { viewport in
            let compact = viewport.size.width < 790
            let margin: CGFloat = category == .profile ? 0 : (compact ? 20 : 32)
            let width = compact ? viewport.size.width : viewport.size.width - 221
            let contentWidth = category == .profile ? max(width, 480) : min(760, max(460, width - 2 * margin))
            HStack(spacing: 0) {
                if !compact {
                    ScrollView { navigation }
                        .frame(width: 220)
                        .background(Color.primary.opacity(0.025))
                    Rectangle().fill(AtlasTheme.line).frame(width: 1)
                }
                ScrollView(contentWidth + 2 * margin > width ? [.vertical, .horizontal] : .vertical) {
                    VStack(alignment: .leading, spacing: category == .profile ? 0 : 24) {
                        if compact {
                            HStack {
                                Label("Settings", systemImage: "gearshape").font(.headline)
                                Spacer()
                                SettingsChoicePicker(title: "Settings section", selection: $category,
                                    choices: SettingsCategory.allCases.map { SettingsChoice($0.title, value: $0, icon: $0.icon) })
                            }
                            .padding(category == .profile ? 16 : 0)
                            Divider()
                        }
                        if category != .profile {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(category.title).font(.system(size: 24, weight: .semibold))
                                Text(category.subtitle).font(.system(size: 12.5)).foregroundStyle(.secondary)
                            }
                        }
                        switch category {
                        case .profile:
                            ProfileSettingsPage(account: account, assistant: assistant, resources: resources, openAccount: { category = .data })
                        case .profiles: BrowserProfilesPage(resources: resources)
                        case .island: AtlasIslandSettings()
                        case .general: generalSettings
                        case .browsing: browsingSettings
                        case .importData: BrowserImportPanel(library: library)
                        case .assistant: assistantSettings
                        case .dotTools: dotToolSettings
                        case .memories: memorySettings
                        case .data: dataSettings
                        case .status: MeshStatusPage(browser: browser, preference: useMesh)
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(margin)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .id(category)
            }
        }
        .background(AtlasTheme.canvas)
        .onAppear { assistant.reloadConfiguration() }
        .sheet(isPresented: $confirmBrowsing) {
            AtlasConfirmation(title: "Clear browsing history and memories?",
                              detail: "Remove the browsing history and saved browser notes stored on this Mac.",
                              actionTitle: "Clear history and memories", destructive: true) {
                library.clearHistory()
                assistant.clearMemories()
            }
        }
        .sheet(isPresented: $confirmChats) {
            AtlasConfirmation(title: "Delete local chat history?",
                              detail: "Remove all saved assistant conversations on this Mac.",
                              actionTitle: "Delete chats", destructive: true) { assistant.clearConversationHistory() }
        }
        .sheet(isPresented: $confirmMemories) {
            AtlasConfirmation(title: "Forget all browser memories?", detail: "Remove every saved page note from this Mac.",
                              actionTitle: "Forget all", destructive: true) { assistant.clearMemories() }
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) { AtlasBrandMark(size: 28); Text("Settings").font(.system(size: 20, weight: .semibold)) }.padding(.horizontal, 19).padding(.top, 22).padding(.bottom, 20)
            Button { category = .profile } label: {
                HStack(spacing: 10) {
                    ProfileAvatar(userID: account.user?.id, size: 38, displayName: account.user?.title ?? resources.profile.name, store: resources.avatars)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.user?.title ?? "Your profile").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Text(account.user.map { "@" + $0.username } ?? "Local profile")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(category == .profile ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).accessibilityLabel("Profile").padding(.horizontal, 9)
            Rectangle().fill(AtlasTheme.line).frame(height: 0.5).padding(.horizontal, 18).padding(.vertical, 18)
            ForEach(SettingsCategory.allCases.filter { $0 != .profile }) { item in
                SettingsNavigationRow(category: item, selected: category == item) { category = item }
            }
            Spacer(minLength: 28)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            if Bundle.main.bundleIdentifier == "com.ziz.native-atlas" { DefaultBrowserSettings() }
            SettingsSection("Tabs and bookmarks") {
                SettingsToggle("Show tabs in the sidebar", isOn: $verticalTabs)
                Divider().padding(.horizontal, 14)
                SettingsToggle("Show bookmarks bar", isOn: $bookmarksBar)
            }
            SettingsSection("Appearance") {
                SettingsRow("Theme") {
                    SettingsChoicePicker(title: "Theme", selection: $appearance, choices: [
                        SettingsChoice("System", value: "system", icon: "circle.lefthalf.filled"),
                        SettingsChoice("Light", value: "light", icon: "sun.max"),
                        SettingsChoice("Dark", value: "dark", icon: "moon")
                    ])
                }
            }
            FestiveSettings()
            SettingsSection("Search & startup") {
                SettingsRow("Default search engine") {
                    SettingsChoicePicker(title: "Search engine", selection: $searchProvider,
                        choices: SearchProvider.allCases.map { SettingsChoice($0.rawValue, value: $0.rawValue) })
                }
                Divider().padding(.horizontal, 14)
                SettingsToggle("Reopen previous tabs on startup", isOn: $restoreTabs)
            }
            SettingsSection("Performance") {
                SettingsToggle("Hardware acceleration", detail: "Restart TACTIX Meridian to apply changes.", isOn: $hardwareAcceleration)
                Divider().padding(.horizontal, 14)
                SettingsToggle("Put inactive tabs to sleep", detail: "Sleeping tabs save memory and reload when you return.", isOn: $resourceSaverEnabled)
                if resourceSaverEnabled {
                    Divider().padding(.horizontal, 14)
                    SettingsRow("Sleep after") {
                        SettingsChoicePicker(title: "Inactive tab timeout", selection: $inactiveMinutes,
                            choices: [5, 15, 30, 60].map { SettingsChoice("\($0) minutes", value: $0) })
                    }
                }
            }
            MacUpdatesSettingsSection()
            HStack(spacing: 12) {
                Button("About TACTIX Meridian") { PublisherCredit.showAbout() }
                    .buttonStyle(SettingsActionButtonStyle())
                Spacer(minLength: 0)
                PublisherCredit()
            }
        }
    }

    private var browsingSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection("Private network") {
                SettingsToggle("Mesh Encrypted Network", detail: meshDetail, isOn: $useMesh)
                    .disabled(!AtlasMesh.current.paired && !useMesh)
            }
            SettingsSection("Page visibility") {
                SettingsToggle("Connect Dot to the current page", detail: "On connected sites, Send can include page text or a snapshot for a visual question. Disconnect the page to exclude it.", isOn: $assistant.configuration.pageContextEnabled)
                    .disabled(!assistant.storageAvailable)
            }
            SettingsSection("Disabled sites", subtitle: "Also applies to subdomains and new browser notes.") {
                if blockedDomains.isEmpty { SettingsNote("No sites have been disabled.", icon: "checkmark.shield") }
                else {
                    ForEach(blockedDomains, id: \.self) { host in
                        SettingsRow(host) {
                            Button("Allow") { library.setVisibility(host: host, allowed: true); assistant.setPageVisibility(true, for: host) }
                                .buttonStyle(SettingsActionButtonStyle()).accessibilityLabel("Allow assistant page context for \(host)")
                        }
                    }
                }
            }
        }
    }

    private var meshDetail: String {
        let mesh = AtlasMesh.current
        if mesh.enabled != useMesh {
            return useMesh ? "Restart TACTIX Meridian to use your paired gateway." : "Restart TACTIX Meridian to return to direct browsing."
        }
        if mesh.enabled && !mesh.available {
            return "The network helper is unavailable. Browsing and cloud access are blocked until you restart TACTIX Meridian or switch off the network and restart."
        }
        if !mesh.paired { return "Pair this Mac with a gateway to use this network." }
        return "Route browsing, Dot and browser services through your paired gateway. Mesh automatically blocks known ads and trackers and restricts cross-site cookies. Connections stop if the gateway disconnects. Restart to apply changes."
    }

    private func openDot(_ route: DotRoute) {
        guard !browser.isPrivate, resources.dot.storageAvailable else { return }
        browser.dotDraft.route = resources.dot.needsSetup ? .setup : route
        browser.runDesk(.ask)
    }

    @ViewBuilder private var dotToolSettings: some View {
        let dot = resources.dot
        if browser.isPrivate || !dot.storageAvailable {
            SettingsNote("Open a regular, unlocked profile to manage Dot tools.", icon: "lock")
        } else if !dot.additions.ready {
            SettingsNote(dot.additions.error ?? "Your tools are still loading.", icon: "lock")
        } else {
            DotLibraryView(dot: dot, draft: browser.dotDraft, tab: .servers, openChat: {
                browser.runDesk(.ask)
            })
        }
    }

    private var assistantSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection("Your Dot") {
                let dot = resources.dot
                SettingsRow(dot.needsSetup ? "Meet your Dot" : dot.name, detail: "Name, avatar and colour") {
                    Button(dot.needsSetup ? "Set up" : "Personalize") { openDot(.setup) }
                        .buttonStyle(SettingsActionButtonStyle())
                }
                if !dot.needsSetup {
                    Divider().padding(.horizontal, 14)
                    SettingsRow("Memory, devices and browser access") {
                        Button("Manage") { openDot(.settings) }.buttonStyle(SettingsActionButtonStyle())
                    }
                    Divider().padding(.horizontal, 14)
                    DotMailboxEditor(dot: dot, inSettings: true)
                }
            }.disabled(browser.isPrivate || !resources.dot.storageAvailable)
            GroqSetupView(assistant: assistant)
            AssistantTuningSettings(assistant: assistant)
            SettingsSection("Writing") {
                SettingsToggle("Check spelling while typing", isOn: $checkSpelling)
                Divider().padding(.horizontal, 14)
                SettingsToggle("Correct spelling automatically", detail: "Excludes URLs and code.", isOn: $automaticCorrection).disabled(!checkSpelling)
            }
        }
    }

    private var memorySettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection("Browser memories") {
                SettingsToggle("Save browser notes", detail: "Let Apple Intelligence use short notes from pages you ask about. Notes stay on this Mac.", isOn: $assistant.configuration.browserMemoriesEnabled).disabled(!assistant.storageAvailable)
            }
            SettingsSection("Saved notes", subtitle: assistant.storageAvailable ? "\(assistant.memories.count) stored on this Mac" : "Unlock local storage to view notes.") {
                if assistant.memories.isEmpty { SettingsNote("Notes you choose to keep will appear here.", icon: "brain") }
                else {
                    ForEach(assistant.memories.reversed()) { memory in
                        SettingsRow(memory.title, detail: memory.note) {
                            Button("Forget") { assistant.forgetMemory(memory.id) }.buttonStyle(SettingsActionButtonStyle())
                                .accessibilityLabel("Forget memory for \(memory.title)")
                        }
                    }
                    Divider().padding(.horizontal, 14)
                    SettingsRow("Remove saved notes") { Button("Forget all…", role: .destructive) { confirmMemories = true }.buttonStyle(SettingsActionButtonStyle(destructive: true)) }
                }
            }
        }
    }

    private var dataSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            AtlasAccountSettingsPage(account: account, resources: resources)
            DisclosureGroup("Private Home connection") {
                HomeAccountPanel(account: resources.home, profileID: resources.profileID).padding(.top, 12)
            }.font(.system(size: 13, weight: .medium))
            SettingsSection("Local protection") {
                SettingsRow("Encrypted browser data", detail: "Bookmarks, history, tabs, chats, notes, profile pictures, banners and your Home session are encrypted on this Mac.") {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                }
                Divider().padding(.horizontal, 14)
                SettingsNote("Website caches, website storage, downloaded files and exports are managed separately.")
                if let error = library.storageError { SettingsNote(error, icon: "exclamationmark.circle") }
            }
            SettingsSection("Chat history") {
                SettingsToggle("Save conversations", detail: "Turning this off removes saved chats. Your current conversation stays open.", isOn: $assistant.configuration.saveConversationHistory).disabled(!assistant.storageAvailable)
            }
            SettingsSection("Clear local data") {
                SettingsRow("History & browser notes", detail: library.storageAvailable && assistant.storageAvailable ? "\(library.history.count) saved pages · \(assistant.memories.count) notes" : "Local storage is locked.") {
                    Button("Clear…", role: .destructive) { confirmBrowsing = true }.buttonStyle(SettingsActionButtonStyle(destructive: true))
                        .disabled(!library.storageAvailable || !assistant.storageAvailable || library.history.isEmpty && assistant.memories.isEmpty)
                }
                Divider().padding(.horizontal, 14)
                SettingsRow("Assistant conversations", detail: assistant.storageAvailable ? "\(assistant.conversations.count) saved on this Mac" : "Local storage is locked.") {
                    Button("Delete…", role: .destructive) { confirmChats = true }.buttonStyle(SettingsActionButtonStyle(destructive: true))
                        .disabled(!assistant.storageAvailable || assistant.conversations.isEmpty && assistant.messages.isEmpty)
                }
            }
        }
    }

}

enum SettingsCategory: String, CaseIterable, Identifiable, Codable {
    // Keep the original raw values for saved window requests.
    var title: String {
        switch self {
        case .assistant: "Dot"
        case .island: "Island"
        default: rawValue
        }
    }
    case profile = "Profile", general = "General", profiles = "Browser profiles", island = "Atlas Island"
    case importData = "Import", browsing = "Browsing", assistant = "Assistant", dotTools = "Dot tools"
    case memories = "Memories", data = "Privacy & data", status = "Status"
    var id: Self { self }
    var icon: String {
        switch self { case .profiles: "person.2"; case .island: "capsule"; case .importData: "square.and.arrow.down"; case .profile: "person.crop.circle"; case .general: "slider.horizontal.3"; case .browsing: "globe"; case .assistant: "sparkles"; case .dotTools: "puzzlepiece.extension"; case .memories: "brain"; case .data: "hand.raised"; case .status: "waveform.path.ecg" }
    }
    var subtitle: String {
        switch self {
        case .profile: "Personalize your profile and see activity on this Mac."
        case .profiles: "Keep different tabs, accounts and website sign-ins in separate profiles."
        case .island: "See live activity and open workspace tools at the top of your display."
        case .general: "Choose your browser’s appearance and startup preferences."
        case .importData: "Bring bookmarks and history from your previous browser."
        case .browsing: "Choose what your assistant can see on the web."
        case .assistant: "Personalize your assistant, choose a model and adjust writing preferences."
        case .dotTools: "Manage MCP servers, plugins and skills for this profile."
        case .memories: "Keep useful context close, on your terms."
        case .data: "Manage your account, security keys, sync and local data."
        case .status: "Check your Mesh connection and service response times."
        }
    }
}

private struct SettingsNavigationRow: View {
    var category: SettingsCategory
    var selected: Bool
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: category.icon).font(.system(size: 14)).frame(width: 19).foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(category.title).font(.system(size: 12.5, weight: selected ? .medium : .regular))
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).frame(height: 37)
                .background(selected ? Color.accentColor.opacity(0.09) : hovered ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
        }.buttonStyle(.plain).onHover { hovered = $0 }.padding(.horizontal, 9).padding(.vertical, 1)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
