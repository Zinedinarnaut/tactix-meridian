import SwiftUI
import UIKit

struct PhoneBrowserMenu: View {
    var browser: PhoneBrowserStore
    var assistant: AssistantStore
    var profile: BrowserProfile
    var avatars: PhoneAvatarStore
    var banner: PhoneBannerStore
    var userID: String? = nil
    var displayName: String? = nil
    var profileVisible = true
    var showProfile: () -> Void
    var showLibrary: () -> Void
    var showSettings: () -> Void
    var showSyncedTabs: () -> Void
    var onPresentationChange: (Bool) -> Void = { _ in }
    @State private var isOpen = false
    @State private var pendingAction: (() -> Void)?
    @State private var changingLayout = false
    @State private var layoutCopy: LayoutCopy?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    private struct LayoutCopy { var url: String; var desktop: Bool; var tabID: UUID; var privateMode: Bool }

    var body: some View {
        Button {
            pendingAction = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            isOpen.toggle()
            if isOpen { onPresentationChange(true) }
        } label: {
            Group {
                if browser.isPrivate {
                    Image(systemName: "eye.slash").font(.system(size: 21)).foregroundStyle(.secondary)
                } else {
                    PhoneProfileAvatar(userID: userID, displayName: displayName ?? profile.name, size: 32,
                        store: avatars, profile: profile, visible: profileVisible && !isOpen)
                }
            }.frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(PhonePressButtonStyle())
        .accessibilityLabel("Profile and browser menu")
        .accessibilityValue(browser.isPrivate ? "Private browsing" : displayName ?? profile.name)
        .accessibilityIdentifier("browser.profile")
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            menuContents
                .presentationCompactAdaptation(horizontal: dynamicTypeSize.isAccessibilitySize ? .sheet : .popover, vertical: .sheet)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .onDisappear(perform: menuDidDisappear)
        }
        .onChange(of: browser.selection) { closeForContextChange() }
        .onChange(of: browser.isPrivate) { closeForContextChange() }
        .onChange(of: profile.id) { closeForContextChange() }
        .onChange(of: userID) { closeForContextChange() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { closeForContextChange() } }
        .onDisappear { closeForContextChange(); onPresentationChange(false) }
        .confirmationDialog("Keep this page and open a new copy?", isPresented: Binding(get: { layoutCopy != nil }, set: { if !$0 { layoutCopy = nil } }), titleVisibility: .visible) {
            if let copy = layoutCopy {
                Button(copy.desktop ? "Open desktop copy" : "Open mobile copy") {
                    browser.openLayoutCopy(url: copy.url, desktop: copy.desktop, sourceTabID: copy.tabID, privateMode: copy.privateMode)
                    layoutCopy = nil
                }
            }
        } message: { Text("The current page may have edits or submitted form data. It will stay open; the new copy won't resubmit a form.") }
    }

    private var menuContents: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Button { perform(showProfile) } label: {
                    PhoneProfileMenuHeader(title: displayName ?? profile.name, userID: userID, profile: profile,
                        banner: banner, avatars: avatars, isPrivate: browser.isPrivate, visible: isOpen && profileVisible)
                }
                .buttonStyle(PhonePressButtonStyle())
                .accessibilityLabel("View profile, " + (browser.isPrivate ? "Private browsing" : displayName ?? profile.name))
                .padding(8)
                Divider().padding(.horizontal, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        action("Bookmarks & history", icon: "book", disclosure: true, action: showLibrary).disabled(browser.isPrivate)
                        action("Tabs from other devices", icon: "laptopcomputer.and.iphone", disclosure: true, action: showSyncedTabs).disabled(browser.isPrivate)
                        action("Settings", icon: "gearshape", disclosure: true, action: showSettings)
                        Divider().padding(.horizontal, 9).padding(.vertical, 4)
                        action("New private tab", icon: "eye.slash") { browser.setPrivate(true); browser.newTab() }
                        NavigationLink {
                            tabActions
                        } label: { row("Tab actions", icon: "ellipsis.circle", disclosure: true) }
                            .buttonStyle(PhonePressButtonStyle())
                    }.padding(.horizontal, 6).padding(.vertical, 3)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .background(PhoneTheme.surface)
            .toolbar(.hidden, for: .navigationBar)
            .accessibilityAction(.escape) { isOpen = false }
        }
        .frame(minWidth: 260, idealWidth: 290, maxWidth: 310)
        .frame(height: verticalSizeClass == .compact ? 280 : browser.isPrivate ? 390 : 420)
    }

    private var tabActions: some View {
        ScrollView {
            VStack(spacing: 0) {
                action("New tab", icon: "plus") { browser.setPrivate(false); browser.newTab() }
                Divider().padding(.horizontal, 9).padding(.vertical, 4)
                action(browser.library.isBookmarked(browser.selectedTab.url) ? "Remove bookmark" : "Bookmark page", icon: "bookmark") { browser.toggleBookmark() }
                    .disabled(browser.isPrivate || browser.selectedTab.isHome || !browser.library.storageAvailable)
                if !browser.selectedTab.isHome {
                    if let url = URL(string: browser.selectedTab.url), MarkdownInline.safeLink(url) != nil {
                        ShareLink(item: url) { row("Share page", icon: "square.and.arrow.up") }.buttonStyle(PhonePressButtonStyle())
                    }
                    action("Find on page", icon: "doc.text.magnifyingglass") {
                        let tabID = browser.selection
                        Task { guard browser.selection == tabID else { return }; await browser.presentFindOnPage() }
                    }.disabled(browser.selectedTab.isLoading)
                    action(browser.selectedTab.requestsDesktopSite ? "Request mobile site" : "Request desktop site", icon: "desktopcomputer", action: requestLayout)
                        .disabled(changingLayout || browser.selectedTab.isLoading)
                    action(browser.selectedTab.isPinned ? "Unpin tab" : "Pin tab", icon: "pin") { browser.setPinned(!browser.selectedTab.isPinned, tabID: browser.selection) }
                    if let host = URL(string: browser.selectedTab.url)?.host {
                        if assistant.configuration.pageContextEnabled {
                            let allowed = browser.library.canRead(browser.selectedTab.url) && assistant.configuration.allowsPageContext(for: browser.selectedTab.url)
                            action(allowed ? "Turn off page context for this site" : "Allow page context for this site", icon: allowed ? "eye.slash" : "eye") {
                                browser.library.setVisibility(host: host, allowed: !allowed); assistant.setPageVisibility(!allowed, for: host)
                            }.disabled(browser.isPrivate || !browser.library.storageAvailable || !assistant.storageAvailable)
                        } else { row("Page context is off in Settings", icon: "eye.slash").foregroundStyle(.secondary) }
                    }
                }
                Divider().padding(.horizontal, 9).padding(.vertical, 4)
                Button(role: .destructive) { perform { browser.closeTab(browser.selection) } } label: { row("Close tab", icon: "xmark", destructive: true) }
                    .buttonStyle(PhonePressButtonStyle())
            }.padding(7)
        }
        .background(PhoneTheme.surface).navigationTitle("This tab").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { isOpen = false }.keyboardShortcut(.cancelAction) } }
    }
    private func action(_ title: String, icon: String, disclosure: Bool = false, action: @escaping () -> Void) -> some View {
        Button { perform(action) } label: { row(title, icon: icon, disclosure: disclosure) }.buttonStyle(PhonePressButtonStyle())
    }
    private func row(_ title: String, icon: String, disclosure: Bool = false, destructive: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 22).foregroundStyle(destructive ? Color.red : Color.secondary)
            Text(title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 3)
            if disclosure { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .foregroundStyle(destructive ? Color.red : Color.primary)
        .padding(.horizontal, 10).padding(.vertical, 4).frame(minHeight: 44).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    private func perform(_ action: @escaping () -> Void) { pendingAction = action; isOpen = false }
    private func menuDidDisappear() {
        guard !isOpen else { return } // A native share sheet may temporarily cover the open popover.
        onPresentationChange(false)
        let action = pendingAction; pendingAction = nil
        // The popover has left its presenter before a root sheet or native page tool opens.
        if let action { Task { @MainActor in action() } }
    }
    private func closeForContextChange() { pendingAction = nil; isOpen = false; layoutCopy = nil }
    private func requestLayout() {
        changingLayout = true
        let tabID = browser.selection, url = browser.selectedTab.url, enabled = !browser.selectedTab.requestsDesktopSite, privateMode = browser.isPrivate
        Task {
            defer { changingLayout = false }
            guard browser.selection == tabID else { return }
            let changed = await browser.requestDesktopSite(enabled)
            if !changed && browser.selection == tabID && browser.isPrivate == privateMode && browser.selectedTab.url == url && browser.error != nil {
                browser.error = nil; layoutCopy = LayoutCopy(url: url, desktop: enabled, tabID: tabID, privateMode: privateMode)
            }
        }
    }
}
