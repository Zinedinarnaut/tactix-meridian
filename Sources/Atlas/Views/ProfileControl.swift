import AppKit
import SwiftUI

@MainActor struct ProfileControl: View {
    var store: BrowserStore
    var resources: BrowserProfileResources
    var exportBookmarks: () -> Void
    private var account: CTOSAccountStore { resources.account }
    @State private var isOpen = false
    @State private var hovered = false
    @Environment(\.openWindow) private var openWindow
    private var displayName: String { store.isPrivate ? "Private" : account.user?.title ?? resources.profile.name }
    private var needsLogin: Bool { account.user == nil || account.state == .needsSignIn }

    var body: some View {
        Button { isOpen.toggle() } label: {
            Group {
                if store.isPrivate {
                    Image(systemName: "eye.slash").font(.system(size: 16)).foregroundStyle(.secondary)
                } else {
                    ProfileAvatar(userID: account.user?.id, size: 25, displayName: displayName, store: resources.avatars, visible: !isOpen)
                }
            }
            .frame(width: AtlasMetrics.profileSize, height: AtlasMetrics.profileSize)
            .background(Color.primary.opacity(hovered || isOpen ? 0.07 : 0), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(displayName + " · Profile and settings").accessibilityLabel(displayName + ", profile and settings")
        .background { ProfileDropdown(presented: $isOpen) { profileMenu } }
        .task(id: account.user?.id) {
            guard !store.isPrivate else { return }
            await resources.avatars.load(for: account.user?.id)
            await resources.banners.load(for: account.user?.id)
        }
        .onChange(of: resources.vault.state) { _, state in
            if state == .ready && !store.isPrivate {
                Task {
                    await account.restore()
                    await resources.avatars.load(for: account.user?.id, force: true)
                    await resources.banners.load(for: account.user?.id, force: true)
                }
            }
        }
    }

    private var profileMenu: some View {
        ProfileMenu(store: store, settings: { perform { settings() } }, incognito: {
            perform { openWindow(id: "private", value: BrowserWindowRequest(profileID: resources.profileID)) }
        }) { panel in
            switch panel {
            case .profiles: profiles
            case .bookmarks: bookmarks
            case .downloads: downloads
            case .extensions: extensions
            case .passwords: passwords
            case .tools: tools
            }
        }
    }

    @ViewBuilder private var profiles: some View {
        Button { perform(openAccount) } label: {
            ProfileMenuIdentityCard(userID: account.user?.id, title: displayName,
                username: account.user?.username, profileName: resources.profile.name,
                needsLogin: needsLogin, avatars: resources.avatars, banners: resources.banners,
                accent: store.atlasAccent)
        }.buttonStyle(.plain).padding(.bottom, 5)
            .accessibilityLabel(needsLogin ? "Sign in or register" : "View profile, " + displayName)
        let profiles = BrowserProfileStore.shared.profiles
        ScrollView {
            VStack(spacing: 1) {
                ForEach(profiles) { profile in
                    ProfileMenuRow(profile.name, icon: profile.icon, checked: profile.id == resources.profileID) {
                        perform {
                            guard profile.id != resources.profileID else { return }
                            do {
                                try BrowserProfileStore.shared.select(profile.id)
                                openWindow(id: "browser", value: BrowserWindowRequest(profileID: profile.id))
                            } catch { store.transientError = error.localizedDescription }
                        }
                    }
                }
            }
        }.frame(height: min(260, CGFloat(profiles.count) * 33))
        separator
        ProfileMenuRow("Manage profiles", icon: "person.2.badge.gearshape") { perform { settings(.profiles) } }
        ProfileMenuRow(needsLogin ? "Sign in or register" : "Account & security", icon: "person.crop.circle") { perform { if needsLogin { openAccount() } else { settings(.data) } } }
    }

    @ViewBuilder private var bookmarks: some View {
        if !store.isPrivate && store.selectedTab.isWebsite {
            let saved = store.library.isBookmarked(store.selectedTab.url)
            ProfileMenuRow(saved ? "Remove bookmark" : "Bookmark this tab", icon: saved ? "star.fill" : "star", shortcut: "⌘D") {
                perform { store.toggleBookmark() }
            }
        }
        ProfileMenuRow("Show bookmarks", icon: "bookmark", shortcut: "⇧⌘B") {
            perform { store.librarySection = .bookmarks; store.showLibrary = true }
        }
        separator
        ProfileMenuRow("Import browser data…", icon: "square.and.arrow.down") { perform { settings(.importData) } }
        ProfileMenuRow("Export bookmarks…", icon: "square.and.arrow.up") { perform(exportBookmarks) }
    }

    @ViewBuilder private var downloads: some View {
        ProfileMenuRow("Show downloads", icon: "arrow.down.circle", shortcut: "⇧⌘J") {
            perform { DispatchQueue.main.async { store.showDownloads = true } }
        }
        if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            ProfileMenuRow("Open Downloads folder", icon: "folder") {
                perform { if !NSWorkspace.shared.open(folder) { store.transientError = "Couldn’t open the Downloads folder." } }
            }
        }
    }

    @ViewBuilder private var extensions: some View {
        ProfileMenuRow("Manage extensions", icon: "puzzlepiece.extension") { perform { store.openExtensions() } }
        ProfileMenuRow("Dot tools", icon: "sparkles") { perform { settings(.dotTools) } }
    }

    @ViewBuilder private var passwords: some View {
        let passwordsApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords")
        if let url = passwordsApp ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") {
            ProfileMenuRow(passwordsApp == nil ? "Open Keychain Access" : "Open Passwords", icon: "key") {
                perform {
                    Task {
                        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                        catch { store.transientError = error.localizedDescription }
                    }
                }
            }
        }
        ProfileMenuRow("Passkeys & security keys", icon: "lock.shield") { perform { settings(.data) } }
    }

    @ViewBuilder private var tools: some View {
        ProfileMenuRow("New window", icon: "macwindow", shortcut: "⌘N") {
            perform { openWindow(id: "browser", value: BrowserWindowRequest(profileID: resources.profileID)) }
        }
        ProfileMenuRow("New Relay Window", icon: "network") {
            perform { openWindow(id: "relay") }
        }
        ProfileMenuRow("History", icon: "clock", shortcut: "⌘Y") {
            perform { store.librarySection = .history; store.showLibrary = true }
        }
        if !store.isPrivate {
            ProfileMenuRow("Workspace", icon: "square.grid.2x2") { perform { DispatchQueue.main.async { store.runDesk(.workspace) } } }
        }
        separator
        ProfileMenuRow("Search tabs", icon: "magnifyingglass", shortcut: "⇧⌘A") { perform { store.runDesk(.tabs) } }
        ProfileMenuRow("Command palette", icon: "command", shortcut: "⌘K") { perform { store.runDesk(.palette) } }
        ProfileMenuRow(store.splitActive ? "Exit split screen" : "Split screen", icon: "rectangle.split.2x1", shortcut: "⌥⌘S") { perform { store.runDesk(.split) } }
        if !store.isPrivate {
            ProfileMenuRow("Open " + (store.dot?.name ?? "Dot"), icon: "bubble.left.and.bubble.right", shortcut: "⇧⌥⌘D") { perform { store.runDesk(.dot) } }
        }
        separator
        ProfileMenuRow("Dot settings", icon: "sparkles") { perform { settings(.assistant) } }
        ProfileMenuRow("About TACTIX Meridian", icon: "info.circle") { perform { PublisherCredit.showAbout() } }
    }

    private var separator: some View { Divider().padding(.horizontal, 6).padding(.vertical, 4) }
    private func settings(_ page: SettingsCategory? = nil) {
        BrowserCommandTarget.shared.presentSettings(page, from: store, using: openWindow)
    }
    private func openAccount() {
        if needsLogin { openWindow(id: "atlas-account", value: resources.profileID) }
        else { settings(.profile) }
    }
    private func perform(_ action: () -> Void) {
        isOpen = false
        if BrowserProfileStore.shared.selectedProfileID != resources.profileID { try? BrowserProfileStore.shared.select(resources.profileID) }
        action()
    }
}

enum ProfileMenuPanel { case profiles, bookmarks, downloads, extensions, passwords, tools }

/// Keep the primary menu fixed while a detail panel opens alongside its row.
/// Build the panel only on demand, especially the profile artwork and list.
@MainActor struct ProfileMenu<Content: View>: View {
    var store: BrowserStore
    var settings: () -> Void
    var incognito: () -> Void
    @ViewBuilder var content: (ProfileMenuPanel) -> Content
    @State private var panel: ProfileMenuPanel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.isPrivate {
                Label("Private browsing", systemImage: "eye.slash")
                    .font(.system(size: 13, weight: .medium)).padding(10)
            } else {
                row(.profiles, "Browser profiles", "person.crop.circle")
            }
            Divider().padding(.vertical, 5).padding(.horizontal, 9)
            row(.bookmarks, "Bookmarks", "bookmark")
            row(.downloads, "Downloads", "arrow.down.circle")
            if !store.isPrivate {
                row(.extensions, "Extensions", "puzzlepiece.extension")
                row(.passwords, "Passwords", "key")
            }
            AtlasMenuRow(icon: "gearshape", title: "Settings", action: settings)
            HStack(spacing: 0) {
                AtlasMenuRow(icon: "eye.slash", title: "Incognito window", action: incognito)
                ChromeButton(icon: "ellipsis", label: "More tools", active: panel == .tools) { panel = panel == .tools ? nil : .tools }
                    .background { ProfileDropdown(presented: presented(.tools), submenu: true) { detail(.tools) } }
            }.padding(.top, 9)
            if !store.isPrivate {
                AtlasAccentSlider(store: store).padding(.top, 12)
            }
        }
        .profileMenuSurface(width: 228)
    }

    private func presented(_ item: ProfileMenuPanel) -> Binding<Bool> {
        Binding(get: { panel == item }, set: { open in
            if open { panel = item } else if panel == item { panel = nil }
        })
    }

    private func row(_ item: ProfileMenuPanel, _ title: String, _ icon: String) -> some View {
        AtlasMenuRow(icon: icon, title: title, disclosure: "chevron.right") { panel = panel == item ? nil : item }
            .background(Color.primary.opacity(panel == item ? 0.055 : 0), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .background { ProfileDropdown(presented: presented(item), submenu: true) { detail(item) } }
    }

    private func detail(_ item: ProfileMenuPanel) -> some View {
        VStack(alignment: .leading, spacing: 1) { content(item) }
            .profileMenuSurface(width: 258)
    }
}

private struct ProfileMenuRow: View {
    let title: String
    let icon: String
    let shortcut: String
    let checked: Bool
    let action: () -> Void
    @State private var hovered = false
    init(_ title: String, icon: String, shortcut: String = "", checked: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.shortcut = shortcut
        self.checked = checked; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: AtlasMetrics.iconSize)).foregroundStyle(.secondary).frame(width: 18)
                Text(verbatim: title).font(.system(size: 12.5)).lineLimit(1)
                Spacer(minLength: 7)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                } else if !shortcut.isEmpty {
                    Text(shortcut).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(hovered ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}
