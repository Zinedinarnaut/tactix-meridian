import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Atlas browser controls", .serialized)
struct AtlasChromeTests {
    @Test func canvasKeepsRoomForTabsAndChat() {
        let narrow = CanvasWindowLayout(width: 860, dotTab: false, panelOpen: true, canvasOpen: true, split: false)
        #expect(narrow.showsPanel && narrow.showsCanvas && narrow.collapseDeck)
        #expect(narrow.canvasAvailable + narrow.panelWidth + 0.5 == 860)

        let wide = CanvasWindowLayout(width: 1200, dotTab: false, panelOpen: true, canvasOpen: true, split: true)
        #expect(wide.showsPanel && wide.showsCanvas && !wide.collapseDeck)
        #expect(wide.canvasAvailable >= CanvasWindowLayout.minimumWidth)
        #expect(wide.deckWidth - wide.canvasAvailable >= 428)

        let fullDot = CanvasWindowLayout(width: 860, dotTab: true, panelOpen: true, canvasOpen: true, split: false)
        #expect(!fullDot.showsPanel && fullDot.showsCanvas && !fullDot.collapseDeck)
        #expect(fullDot.deckWidth - fullDot.canvasAvailable >= 368)

        let hidden = CanvasWindowLayout(width: 860, dotTab: false, panelOpen: false, canvasOpen: true, split: false)
        #expect(!hidden.showsPanel && !hidden.showsCanvas && !hidden.collapseDeck)
    }

    @Test func visibilityUsesBothReadersAndRespectsParentRestrictions() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let library = LibraryStore(directory: fixture.temp, vault: fixture.vault)
        let browser = BrowserStore(restoreSession: false, library: library, resourceDefaults: fixture.defaults)
        let other = BrowserStore(isPrivate: true, library: library, resourceDefaults: fixture.defaults)
        defer { browser.closeWindow(); other.closeWindow() }
        let visibility = SiteVisibility(store: browser, assistant: fixture.store)
        #expect(!visibility.editable)
        browser.selectedTab.url = "https://EXAMPLE.org/"
        #expect(visibility.allowed)
        visibility.setAllowed(false)
        let subdomain = "https://docs.example.org/"
        #expect(!library.canRead(subdomain))
        #expect(!fixture.store.configuration.allowsPageContext(for: subdomain))
        browser.selectedTab.url = subdomain
        #expect(visibility.parentRestriction == "example.org")
        visibility.setAllowed(true)
        #expect(!visibility.allowed)
        browser.selectedTab.url = "https://notexample.org/"
        #expect(visibility.allowed)
        other.selectedTab.url = "https://example.org/"
        let hidden = SiteVisibility(store: other, assistant: fixture.store)
        #expect(!hidden.editable)
        hidden.setAllowed(true)
        browser.selectedTab.url = other.selectedTab.url
        #expect(!visibility.allowed)
        visibility.setAllowed(true)
        #expect(visibility.allowed)
        #expect(!hidden.allowed)
        fixture.store.configuration.pageContextEnabled = false
        #expect(!visibility.editable)
        #expect(!visibility.allowed)
    }

    @Test func accentFollowsCurrentProfileWithoutChangingPrivatePreferences() throws {
        let a = try WorkspaceFixture(), b = try WorkspaceFixture()
        defer { a.clean(); b.clean() }
        func window(_ fixture: WorkspaceFixture, privateMode: Bool = false) -> BrowserStore {
            BrowserStore(isPrivate: privateMode, restoreSession: false,
                         library: LibraryStore(directory: fixture.temp, vault: fixture.vault),
                         resourceDefaults: fixture.defaults)
        }
        let first = window(a), second = window(a), other = window(b), hidden = window(a, privateMode: true)
        defer { [first, second, other, hidden].forEach { $0.closeWindow() } }
        let original = first.atlasAccentHue
        first.setAtlasAccentHue(0.43)
        first.setAtlasAccentHue(.nan)
        hidden.setAtlasAccentHue(0.13)
        #expect(second.atlasAccentHue == 0.43)
        #expect(other.atlasAccentHue == original)
        #expect(a.defaults.double(forKey: "Atlas.chrome.accentHue") == 0.43)
        second.resetAtlasAccent()
        #expect(first.atlasAccentHue == original)
        #expect(a.defaults.object(forKey: "Atlas.chrome.accentHue") == nil)
    }

    @Test func compactHomeKeepsComposerInView() {
        let small = NewTabLayout(size: .init(width: 210, height: 230))
        #expect(small.compact && !small.showsGreeting)
        #expect(small.width <= 210 && small.top + 42 + 102 <= 230)
        let large = NewTabLayout(size: .init(width: 1370, height: 810))
        #expect(large.showsGreeting && !large.compact)
        #expect(large.top + 42 + 305 <= 810)
        #expect((770...800).contains(large.width))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderProfileMenu() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"]))
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let library = LibraryStore(directory: fixture.temp, vault: fixture.vault)
        for isPrivate in [false, true] {
            let store = BrowserStore(isPrivate: isPrivate, restoreSession: false, library: library, resourceDefaults: fixture.defaults)
            defer { store.closeWindow() }
            let menu = ProfileMenu(store: store, settings: {}, incognito: {}) { _ in EmptyView() }
            let view = NSHostingView(rootView: menu)
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.close() }
            for mode in ["dark", "light"] {
                window.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
                window.setContentSize(view.fittingSize)
                try await Task.sleep(for: .milliseconds(80))
                view.layoutSubtreeIfNeeded()
                #expect(view.bounds.width == 228)
                #expect(view.bounds.height <= (isPrivate ? 222 : 338))
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("menu-\(isPrivate ? "private" : "regular")-\(mode).png"))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderHome() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let store = BrowserStore(restoreSession: false, library: .init(directory: f.temp, vault: f.vault),
                                 resourceDefaults: f.defaults)
        defer { store.closeWindow() }
        let view = NSHostingView(rootView: NewTabView(store: store))
        view.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1370, height: 810),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (name, width, height) in [("home", 1370, 810), ("split", 250, 380), ("dark", 940, 540)] {
            window.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: height))
            try await Task.sleep(for: .milliseconds(140))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("atlas-\(name).png"))
        }
    }
}
