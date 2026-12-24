import Foundation
import Testing
import ChromiumBridge
@testable import Atlas

@MainActor private final class ResourceFixtureView: NCChromiumView {
    var fixtureURL = ""
    var forcedCloses = 0
    var cancellations = 0
    override var browserReady: Bool { true }
    override var isLoading: Bool { false }
    override var pageURL: String { fixtureURL }
    override func loadURL(_ url: String) { fixtureURL = url }
    override func close() { forcedCloses += 1 }
    override func cancelResourceSleep() { cancellations += 1 }
}

@MainActor private final class ResourceFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctOS-resource-test-" + UUID().uuidString)
    let suite = "ctOS-resource-test-" + UUID().uuidString
    let defaults: UserDefaults
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var inspections = 0
    var closes = 0
    var creations = 0
    var inspection: ((NCChromiumView) async -> TabResourceSnapshot)?
    var close: ((NCChromiumView, String, @escaping @MainActor () -> Bool) async -> Bool)?
    var store: BrowserStore!
    init(isPrivate: Bool = false) {
        defaults = UserDefaults(suiteName: suite)!
        let library = LibraryStore(directory: directory,
            vault: EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: MemoryVaultKeyStore()))
        let engine = ResourceSaverEngine(inspect: { [unowned self] view in
            inspections += 1
            if let inspection { return await inspection(view) }
            return TabResourceSnapshot(known: true, token: "fixture-safe-token", url: view.pageURL)
        }, close: { [unowned self] view, token, eligibility in
            closes += 1
            if let close { return await close(view, token, eligibility) }
            return eligibility()
        }, makeView: { [unowned self] _ in
            creations += 1
            return ResourceFixtureView(frame: .zero)
        })
        store = BrowserStore(isPrivate: isPrivate, restoreSession: false, library: library,
            resourceDefaults: defaults, resourceClock: { [unowned self] in now }, resourceEngine: engine)
    }
    func inactive() -> BrowserTab {
        let tab = store.newTab(url: "https://readonly.fixture.test/article", select: false)
        _ = store.engine(for: tab)
        return tab
    }
    func cleanup() {
        store.closeWindow(); store = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("Conservative tab resource saving", .serialized)
@MainActor
struct ResourceSaverTests {
    @Test("The default timer uses fifteen inactive minutes and respects opt-out")
    func automaticInactivityAndWake() async throws {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive(); tab.title = "Read-only article"
        let oldView = try #require(tab.webView)
        oldView.zoomLevel = 1.5
        tab.toggleMute()
        #expect(tab.isMuted && oldView.audioMuted)
        let id = tab.id, generation = tab.engineGeneration, selected = fixture.store.selection
        fixture.now.addTimeInterval(899)
        await fixture.store.checkResourceSaver()
        #expect(!tab.isSleeping && fixture.inspections == 0)
        fixture.defaults.set(false, forKey: ResourceSaverPreferences.enabledKey)
        fixture.now.addTimeInterval(1)
        await fixture.store.checkResourceSaver()
        #expect(fixture.inspections == 0)
        fixture.defaults.set(true, forKey: ResourceSaverPreferences.enabledKey)
        await fixture.store.checkResourceSaver()
        #expect(tab.isSleeping && tab.webView == nil && tab.sleepingSince == fixture.now)
        #expect(fixture.closes == 1 && fixture.store.sleepingTabCount == 1)
        #expect(tab.id == id && tab.title == "Read-only article" && tab.url == "https://readonly.fixture.test/article")
        #expect(fixture.store.selection == selected && tab.engineGeneration != generation)
        fixture.store.wakeTab(id)
        let replacement = fixture.store.engine(for: tab)
        #expect(replacement !== oldView && !tab.isSleeping && tab.sleepingSince == nil)
        #expect(fixture.store.selection == id && tab.id == id && tab.title == "Read-only article")
        #expect(replacement.pageURL == tab.url && replacement.zoomLevel == 1.5 && fixture.creations == 2)
        #expect(tab.isMuted && replacement.audioMuted)
        tab.toggleMute()
        #expect(!tab.isMuted && !replacement.audioMuted)
    }

    @Test("Inactive time begins when leaving a tab, rather than when it was first selected")
    func leavingTabRestartsInactivity() async {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive()
        fixture.store.select(tab.id)
        fixture.now.addTimeInterval(10_000)
        let other = fixture.store.newTab()
        await fixture.store.checkResourceSaver()
        #expect(!tab.isSleeping && fixture.store.selection == other.id && fixture.inspections == 0)
        #expect(tab.lastActiveAt == fixture.now)
        fixture.defaults.set(1, forKey: ResourceSaverPreferences.inactiveMinutesKey)
        #expect(ResourceSaverPreferences.inactivityInterval(in: fixture.defaults) == 900)
        fixture.defaults.set(5, forKey: ResourceSaverPreferences.inactiveMinutesKey)
        #expect(ResourceSaverPreferences.inactivityInterval(in: fixture.defaults) == 300)
    }

    @Test("Selection, pinning, private mode, loading, assistant use and downloads prevent inspection", arguments: ["selected", "pinned", "private", "loading", "agent", "writing", "download"])
    func protectedTabs(_ kind: String) async {
        let fixture = ResourceFixture(isPrivate: kind == "private"); defer { fixture.cleanup() }
        let tab = fixture.inactive()
        switch kind {
        case "selected": fixture.store.select(tab.id)
        case "pinned": fixture.store.togglePin(tab)
        case "loading": tab.isLoading = true
        case "agent": fixture.store.activeAgentTabID = tab.id
        case "writing": fixture.store.writingRequest = WritingRequest(tabID: tab.id, url: tab.url, text: "synthetic", editable: true, kind: "spell")
        case "download": fixture.store.downloads = [DownloadItem(id: 1, name: "Fixture", path: "", percent: 10, complete: false, canceled: false, sourceTabID: tab.id)]
        default: break
        }
        #expect(!fixture.store.canPutTabToSleep(tab.id))
        #expect(await !fixture.store.putTabToSleep(tab.id))
        #expect(tab.webView != nil && !tab.isSleeping && fixture.inspections == 0 && fixture.closes == 0)
    }

    @Test("Media, capture, unsaved input, editors and unknown state never reach close", arguments: ["unknown", "media", "webAudio", "capture", "form", "editor", "download", "missingToken", "wrongURL"])
    func inspectedProtections(_ kind: String) async {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive()
        fixture.inspection = { view in
            TabResourceSnapshot(known: kind != "unknown", playingMedia: kind == "media", unsavedForm: kind == "form",
                editable: kind == "editor", capturedMedia: kind == "capture", downloading: kind == "download",
                webAudio: kind == "webAudio", token: kind == "missingToken" ? "" : "fixture-safe-token",
                url: kind == "wrongURL" ? "https://changed.fixture.test/" : view.pageURL)
        }
        #expect(await !fixture.store.putTabToSleep(tab.id))
        #expect(tab.webView != nil && !tab.isSleeping && fixture.closes == 0 && tab.resourceProtectionReason != nil)
    }

    @Test("A changed selection, same-URL navigation, assistant or writing request cancels an asynchronous inspection", arguments: ["selection", "navigation", "agent", "writing", "closed"])
    func staleInspection(_ change: String) async throws {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive(); let selected = fixture.store.selection
        var pending: CheckedContinuation<TabResourceSnapshot, Never>?
        fixture.inspection = { _ in await withCheckedContinuation { pending = $0 } }
        let request = Task { await fixture.store.putTabToSleep(tab.id) }
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let continuation = try #require(pending)
        switch change {
        case "selection": fixture.store.select(tab.id); fixture.store.select(selected)
        case "navigation": fixture.store.navigateToURL(tab.url, tab: tab)
        case "agent": fixture.store.activeAgentTabID = tab.id; fixture.store.activeAgentTabID = nil
        case "writing":
            fixture.store.writingRequest = WritingRequest(tabID: tab.id, url: tab.url, text: "synthetic", editable: true, kind: "spell")
            fixture.store.writingRequest = nil
        default: fixture.store.closeWindow()
        }
        continuation.resume(returning: TabResourceSnapshot(known: true, token: "fixture-safe-token", url: tab.url))
        #expect(await !request.value)
        #expect(!tab.isSleeping && fixture.closes == 0)
        if change == "closed" { #expect(fixture.store.transientError == nil) }
    }

    @Test("A refused native close retains the same browser, and a real acknowledgement is required")
    func requiresCloseAcknowledgement() async throws {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive(); let original = try #require(tab.webView)
        var pending: CheckedContinuation<Bool, Never>?
        fixture.close = { _, _, eligibility in
            guard eligibility() else { return false }
            return await withCheckedContinuation { pending = $0 }
        }
        let request = Task { await fixture.store.putTabToSleep(tab.id) }
        for _ in 0..<100 where pending == nil { await Task.yield() }
        #expect(!tab.isSleeping && tab.webView === original && tab.isCheckingSleep)
        try #require(pending).resume(returning: false)
        #expect(await !request.value)
        #expect(tab.webView === original && !tab.isSleeping && !tab.isCheckingSleep)
        pending = nil
        let next = Task { await fixture.store.putTabToSleep(tab.id) }
        for _ in 0..<100 where pending == nil { await Task.yield() }
        fixture.store.select(tab.id)
        try #require(pending).resume(returning: true)
        #expect(await next.value)
        #expect(!tab.isSleeping && tab.webView == nil && fixture.store.selection == tab.id)
        let replacement = fixture.store.engine(for: tab)
        #expect(replacement !== original && replacement.pageURL == tab.url)
    }

    @Test("Late callbacks from a reclaimed browser cannot create tabs, downloads or errors")
    func lateCallbacksAreIgnored() async throws {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive(); let oldView = try #require(tab.webView)
        #expect(await fixture.store.putTabToSleep(tab.id))
        fixture.store.wakeTab(tab.id); _ = fixture.store.engine(for: tab)
        let tabCount = fixture.store.tabs.count
        fixture.store.chromiumView(oldView, didRequestNewTab: "https://late.fixture.test/")
        fixture.store.chromiumView(oldView, didFailLoad: "late fixture error")
        fixture.store.chromiumView(oldView, didUpdateDownload: ["id": 99, "name": "late fixture"])
        fixture.store.chromiumView(oldView, didRequestAssistance: "synthetic late selection", editable: true)
        fixture.store.chromiumViewDidUpdateState(oldView)
        #expect(fixture.store.tabs.count == tabCount && fixture.store.downloads.isEmpty && tab.error == nil && fixture.store.transientError == nil)
    }

    @Test("A final synchronous eligibility guard observes changes during the native recheck", arguments: ["selection", "writing", "disabled", "pinned"])
    func finalNativeEligibility(_ change: String) async throws {
        let fixture = ResourceFixture(); defer { fixture.cleanup() }
        let tab = fixture.inactive(); let original = try #require(tab.webView)
        fixture.now.addTimeInterval(900)
        var eligibility: (@MainActor () -> Bool)?
        var pending: CheckedContinuation<Bool, Never>?
        fixture.close = { _, _, guardClose in
            eligibility = guardClose
            return await withCheckedContinuation { pending = $0 }
        }
        let pass = Task { await fixture.store.checkResourceSaver() }
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let finalGuard = try #require(eligibility)
        switch change {
        case "selection": fixture.store.select(tab.id)
        case "writing": fixture.store.writingRequest = WritingRequest(tabID: tab.id, url: tab.url, text: "synthetic", editable: true, kind: "spell")
        case "disabled": fixture.defaults.set(false, forKey: ResourceSaverPreferences.enabledKey)
        default: fixture.store.togglePin(tab)
        }
        #expect(!finalGuard())
        try #require(pending).resume(returning: finalGuard())
        await pass.value
        #expect(!tab.isSleeping && tab.webView === original)
    }

    @Test("An incomplete native snapshot is never treated as a safe empty page")
    func incompleteSnapshotFailsClosed() {
        #expect(TabResourceSnapshot([:]).protectionReason != nil)
        #expect(TabResourceSnapshot(["known": true, "token": "synthetic", "url": "https://fixture.test/"]).protectionReason != nil)
    }
}
