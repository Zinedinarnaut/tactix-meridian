import AppKit
import Testing
@testable import Atlas

@MainActor @Suite("Atlas Desk", .serialized)
struct DeskTests {
    @Test func commandsRecognizeShortcutsAndRespectPrivateWindows() {
        #expect(WorkspaceSection.notebook.title == DeskAction.answers.rawValue)
        #expect(WorkspaceSection.notebook.rawValue == "Notebook")
        #expect(DeskAction.answers.researchSection == .notebook && DeskAction.notebook.page == .notebook)
        #expect(PaletteSearch.commands("noteb", isPrivate: false, website: false).first == .notebook)
        #expect(PaletteSearch.commands("web clipping", isPrivate: false, website: true).first == .clip)
        for term in ["research", "web search", "GitHub", "Wikipedia"] {
            #expect(PaletteSearch.commands(term, isPrivate: false, website: true) == [.dot])
            #expect(PaletteSearch.commands(term, isPrivate: true, website: true).isEmpty)
        }
        #expect(PaletteSearch.commands("POmodoro", isPrivate: false, website: false) == [.timer])
        #expect(PaletteSearch.commands("side by side", isPrivate: false, website: true) == [.split])
        #expect(!PaletteSearch.commands("", isPrivate: false, website: false).contains(.clip))
        #expect(PaletteSearch.commands("settings", isPrivate: false, website: false).contains(.settings))
        let restricted: Set<DeskAction> = [.corkboard, .whiteboard, .notebook, .clipboard, .clip, .history, .mindMap, .brainstorm, .settings]
        let results = PaletteSearch.commands("", isPrivate: true, website: true)
        #expect(restricted.isDisjoint(with: results))
        #expect(results.contains(.split))
    }

    @Test func deskTabsKeepBrowsingStateSeparate() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let store = BrowserStore(restoreSession: false, library: fixture.library)
        let incognito = BrowserStore(isPrivate: true, library: fixture.library)
        defer { store.closeWindow(); incognito.closeWindow() }
        store.navigateToURL("https://example.org/")
        let site = store.selection
        let actions: [DeskAction] = [.notebook, .clipboard, .history, .mindMap, .corkboard]
        for action in actions {
            store.runDesk(action)
            let tab = store.selection
            #expect(store.selectedTab.internalPage == action.page)
            #expect(!store.selectedTab.isWebsite && store.selectedTab.webView == nil)
            store.runDesk(action)
            #expect(store.selection == tab)
            incognito.runDesk(action)
        }
        #expect(store.tabs.count == actions.count + 1)
        #expect(incognito.tabs.count == 1 && incognito.selectedTab.isHome)
        #expect(fixture.library.history.isEmpty)
        let saved = try #require(fixture.library.restoreSession())
        #expect(saved.tabs.map(\.id) == [site])
        #expect(saved.selection == site)
    }

    @Test func settingsReuseOneNativeTabPerWindowAndRespectPrivateBrowsing() {
        let fixture = Fixture()
        defer { fixture.close() }
        let first = BrowserStore(restoreSession: false, library: fixture.library)
        let second = BrowserStore(restoreSession: false, library: fixture.library)
        let incognito = BrowserStore(isPrivate: true, restoreSession: false, library: fixture.library)
        defer { first.closeWindow(); second.closeWindow(); incognito.closeWindow() }

        let home = first.selection
        first.runDesk(.settings)
        let settings = first.selectedTab
        #expect(first.showingSettings && settings.internalPage == .settings)
        #expect(!settings.isWebsite && settings.webView == nil)
        first.openSettings(.assistant)
        #expect(first.selectedTab === settings && first.settingsCategory == .assistant)
        first.select(home)
        #expect(!first.showingSettings)
        first.openSettings()
        #expect(first.selectedTab === settings && first.settingsCategory == .assistant)
        second.openSettings(.profile)
        #expect(second.showingSettings && second.selectedTab.id != settings.id)
        #expect(second.settingsCategory == .profile && first.settingsCategory == .assistant)
        first.openSettings(.browsing)
        #expect(first.selectedTab === settings && first.settingsCategory == .browsing)
        #expect(second.settingsCategory == .profile && first.tabs.count == 2 && second.tabs.count == 2)

        let privateHome = incognito.selectedTab
        incognito.openSettings(.profile)
        incognito.runDesk(.settings)
        #expect(!incognito.showingSettings && incognito.tabs.count == 1)
        #expect(incognito.selectedTab === privateHome && privateHome.isHome)
    }

    @Test func settingsCloseReturnsToItsSourceWithoutSavingOrReopeningSettings() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let store = BrowserStore(restoreSession: false, library: fixture.library)
        defer { store.closeWindow() }
        store.navigateToURL("https://example.org/")
        let first = store.selectedTab
        let last = store.newTab(url: "https://example.net/")
        store.openSettings(.general)
        let settings = store.selectedTab
        store.select(first.id)
        store.openSettings(.importData)
        #expect(store.selectedTab === settings && store.settingsCategory == .importData)
        let saved = try #require(fixture.library.restoreSession())
        #expect(saved.tabs.map(\.id) == [first.id, last.id])
        #expect(saved.selection == first.id && fixture.library.history.isEmpty)
        store.closeTab(settings.id)
        #expect(store.selectedTab === first && !store.showingSettings)
        store.reopenClosedTab()
        #expect(store.tabs.map(\.id) == [first.id, last.id])

        store.openSettings()
        store.closeTab(first.id)
        #expect(store.showingSettings)
        store.closeTab(store.selection)
        #expect(store.selectedTab === last && store.tabs.count == 1)
    }

    @Test func settingsTemporarilyParkSplitAndRestoreItsActivePane() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let store = BrowserStore(restoreSession: false, library: fixture.library)
        defer { store.closeWindow() }
        store.navigateToURL("https://example.org/")
        let left = store.selection
        let right = store.newTab(url: "https://example.net/", select: false).id
        try #require(store.setSplitPanes([left, right]))
        store.showLibrary = true
        store.showAssistant = true
        store.openSettings(.browsing)
        #expect(store.showingSettings && !store.splitActive && store.splitPaneIDs == [left, right])
        #expect(!store.showLibrary && !store.showAssistant)
        store.closeTab(store.selection)
        #expect(store.selection == left && store.splitActive)
        #expect(store.visibleTabs.map(\.id) == [left, right])
        #expect(store.showLibrary && store.showAssistant)
    }

    @Test func webClipSourcesAndCrops() throws {
        let full = "https://example.org/notes?q=work#anchor"
        #expect(AtlasClipSource.source(full) == "https://example.org/notes")
        #expect(AtlasClipSource.source(full, includeQuery: true) == "https://example.org/notes?q=work")
        for url in ["file:///tmp/a", "data:,hello", "javascript:alert(1)", "https://a:b@example.test/", "atlas://board", ""] {
            #expect(AtlasClipSource.source(url) == nil)
        }
        let png = try makeImage()
        let result = try #require(AtlasClipSource.crop(png, region: .init(x: 0, y: 0.25, width: 0.5, height: 0.5)))
        #expect(BoardImage.decode(result)?.size == CGSize(width: 20, height: 12))
        #expect(AtlasClipSource.crop(png, region: .init(x: 2, y: 2, width: 1, height: 1)) == nil)
        #expect(AtlasClipSource.crop(png, region: nil) == png)
    }

    @Test func clipboardIgnoresConcealedAndSensitiveCopies() {
        for type in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", "org.nspasteboard.AutoGeneratedType", "public.file-url"] {
            #expect(!ClipboardPrivacy.allowsTypes([.string, .init(type)]))
        }
        for text in ["", "  ", "123 456", "PASSWORD: synthetic", "api_key=sample", "https://example.org/?code=synthetic",
                     "https://user:demo@example.org/", String(repeating: "x", count: 33000)] {
            #expect(!ClipboardPrivacy.allowsText(text))
        }
        #expect(ClipboardPrivacy.allowsText("Great clip to save"))
        #expect(ClipboardPrivacy.allowsText("https://example.org/new-article-to-read"))
    }

    @Test func clipboardOptInEncryptedBoundedPausedAndClearable() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let clipboard = fixture.clipboard
        #expect(!clipboard.enabled)
        clipboard.remember(.init(text: "ignored"))
        #expect(clipboard.entries.isEmpty)
        clipboard.setEnabled(true)
        for i in 1...47 { clipboard.remember(.init(text: "Test note \(i)")) }
        #expect(clipboard.entries.count == 40)
        clipboard.remember(.init(text: "Test note 19"))
        clipboard.remember(.init(text: "654321"))
        #expect(clipboard.entries.count == 40 && clipboard.entries.first?.text == "Test note 19")
        #expect(clipboard.entries.filter { $0.text == "Test note 19" }.count == 1)
        let bytes = try Data(contentsOf: fixture.vault.recordURL(for: AtlasClipboardStore.key))
        #expect(bytes.range(of: Data("Test note".utf8)) == nil)
        let board = fixture.board
        let entry = try #require(clipboard.entries.first)
        #expect(clipboard.copy(entry))
        #expect(board.string(forType: .string) == entry.text)
        clipboard.remove(entry.id)
        #expect(!clipboard.copy(entry))
        let png = try makeImage()
        clipboard.remember(.init(image: png))
        clipboard.setEnabled(false)
        clipboard.remember(.init(text: "do not retain me"))
        let again = AtlasClipboardStore(vault: fixture.vault, defaults: fixture.defaults, pasteboard: { board })
        again.start(library: fixture.library)
        #expect(!again.enabled && again.entries.count == 40)
        let image = try #require(again.entries.first)
        #expect(image.image == png)
        #expect(again.copy(image) && board.data(forType: .png) == png)
        again.clear()
        let saved = try fixture.vault.read([AtlasClipboardEntry].self, key: AtlasClipboardStore.key)
        #expect(saved?.isEmpty == true)
        #expect(board.data(forType: .png) == png)
    }

    @Test func brokenClipboardIsNeverOverwritten() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let key = AtlasClipboardStore.key
        try fixture.vault.write("newer-format", key: key)
        let again = AtlasClipboardStore(vault: fixture.vault, defaults: fixture.defaults)
        again.start(library: fixture.library)
        again.setEnabled(true)
        again.clear()
        let value = try fixture.vault.read(String.self, key: key)
        #expect(value == "newer-format")
        #expect(!again.ready && !again.enabled && again.error != nil)
    }

    private func makeImage() throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 24,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @MainActor private final class Fixture {
        let vault: EncryptedVault
        let name = "AtlasDeskTests-" + UUID().uuidString
        let defaults: UserDefaults
        let board = NSPasteboard.withUniqueName()
        let library: LibraryStore
        let clipboard: AtlasClipboardStore
        init() {
            defaults = UserDefaults(suiteName: name)!
            vault = EncryptedVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(name),
                                   keyStore: MemoryVaultKeyStore())
            library = LibraryStore(directory: vault.directory, vault: vault)
            clipboard = AtlasClipboardStore(vault: vault, defaults: defaults, pasteboard: { [board] in board })
            clipboard.start(library: library)
        }
        func close() {
            clipboard.setEnabled(false)
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: vault.directory)
        }
    }
}
