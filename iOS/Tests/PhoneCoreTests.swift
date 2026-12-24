import Foundation
import Testing
import WebKit
#if canImport(CTOSBrowser)
@testable import CTOSBrowser
#else
@testable import PhoneCoreHarness
#endif

@Suite("iPhone browser core", .serialized)
@MainActor struct PhoneCoreTests {
    @Test func encryptedLibraryRestoresTabsScrollAndSiteVisibility() throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let library = PhoneLibraryStore(vault: fixture.vault)
        library.toggleBookmark(title: "日本語 fixture", url: "https://example.com/article")
        library.record(title: "Read fixture", url: "https://example.org/page")
        library.setVisibility(host: "example.com", allowed: false)
        let tab = PhoneSavedTab(id: UUID(), title: "Page", url: "https://example.org", isPinned: true, scrollX: 0, scrollY: 412)
        library.saveSession(.init(tabs: [tab], selection: tab.id))
        let reopened = PhoneLibraryStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        #expect(reopened.bookmarks.count == 1 && reopened.history.count == 1)
        #expect(!reopened.canRead("https://sub.example.com/page") && reopened.canRead("https://example.org"))
        #expect(reopened.restoreSession()?.tabs.first?.scrollY == 412)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.vault.directory, includingPropertiesForKeys: nil)
        for file in files {
            let data = try Data(contentsOf: file)
            #expect(file.pathExtension == "ctvault")
            #expect(!String(decoding: data, as: UTF8.self).contains("example"))
        }
        library.clearHistory()
        #expect(library.history.isEmpty && library.bookmarks.count == 1)
    }
    @Test func corruptLibraryIsPreservedAndCannotBeOverwrittenWithEmptyState() throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = PhoneLibraryStore(vault: fixture.vault)
        first.toggleBookmark(title: "Saved", url: "https://example.com")
        let url = try fixture.vault.recordURL(for: "phone-sites-v1")
        var bytes = try Data(contentsOf: url); bytes[bytes.count-1] ^= 1; try bytes.write(to: url)
        let library = PhoneLibraryStore(vault: EncryptedVault(directory: fixture.vault.directory, keyStore: fixture.keys))
        #expect(!library.storageAvailable && library.storageError != nil)
        library.toggleBookmark(title: "Replacement", url: "https://example.org")
        #expect(try Data(contentsOf: url) == bytes)
    }
    @Test func lateRefreshCompletionCannotEndTheNextPagesPull() throws {
        let session = PhoneRefreshSession()
        let firstPage = try #require(session.begin())
        #expect(session.begin() == nil) // A second gesture cannot start a duplicate reload.
        session.cancel() // Tab switch, private-mode switch, detach, stop, or process termination.
        let nextPage = try #require(session.begin())
        #expect(!session.contains(firstPage))
        #expect(!session.finish(firstPage)) // WebKit may deliver the old cancellation later.
        #expect(session.contains(nextPage))
        #expect(session.finish(nextPage))
        #expect(!session.contains(nextPage))
        #expect(session.begin() != nil)
    }
    @Test func resourcePolicyProtectsEveryUnsafeAndUnknownState() {
        let safe = PhoneTabResourceState(known: true, safeGET: true)
        #expect(safe.canSleep)
        for index in 0..<9 {
            var state = safe
            switch index {
            case 0: state.isSelected = true
            case 1: state.isPrivate = true
            case 2: state.isPinned = true
            case 3: state.isLoading = true
            case 4: state.hasMedia = true
            case 5: state.hasCapture = true
            case 6: state.hasDirtyForm = true
            case 7: state.known = false
            default: state.safeGET = false
            }
            #expect(!state.canSleep)
        }
    }
    @Test func publicProfileRejectsSecretsLoopbackAndWrongVersion() throws {
        let pin = String(repeating: "a", count: 64)
        for json in ["{\"version\":1,\"endpoint\":{\"url\":\"https://localhost:8790\",\"certificateSHA256\":\"\(pin)\"}}",
                     "{\"version\":2,\"endpoint\":{\"url\":\"https://home.local:8790\",\"certificateSHA256\":\"\(pin)\"}}",
                     "{\"version\":1,\"ownerToken\":\"secret\",\"endpoint\":{\"url\":\"https://home.local:8790\",\"certificateSHA256\":\"\(pin)\"}}"] {
            #expect(throws: (any Error).self) { try HomeConnectionProfile.read(Data(json.utf8)).phoneEndpoint() }
        }
    }
    @Test func nativeSignInStoresOnlyEncryptedSessionAndSignOutCanBeRetried() async throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let api = PhoneFixtureAPI()
        let store = try await PhoneFixture.account(storage: fixture, api: api)
        await store.signIn(username: " Fixture ", password: "not-a-real-password")
        #expect(await api.lastUsername == "fixture")
        #expect(await api.lastDeviceName == "Meridian on iPhone")
        #expect(store.user?.username == "fixture" && store.statusLabel == "Connected")
        await api.failLogout(true)
        await store.signOut()
        #expect(store.user == nil && store.hasPendingRevocation)
        let pending = try fixture.vault.read(HomeAccountRecord.self, key: "phone-home-session")
        #expect(pending?.account == nil && pending?.pendingRevocation != nil)
        await api.failLogout(false)
        await store.finishSignOut()
        #expect(!store.hasPendingRevocation)
        #expect(try fixture.vault.read(HomeAccountRecord.self, key: "phone-home-session") == nil)
    }
    @Test func unauthorizedMeRotatesOnceAndPersistsReplacementTokens() async throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let api = PhoneFixtureAPI()
        let store = try await PhoneFixture.account(storage: fixture, api: api)
        await store.signIn(username: "fixture", password: "not-a-real-password")
        await store.refresh()
        #expect(await api.refreshCount == 1)
        #expect(store.statusLabel == "Connected")
        let record = try fixture.vault.read(HomeAccountRecord.self, key: "phone-home-session")
        #expect(record?.account?.session.accessToken == PhoneFixture.response(rotated: true).session.accessToken)
        #expect(record?.refreshPending == false)
    }
    @Test func cancelledSignInResponseBecomesPendingRevocationWithoutActivatingAccount() async throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let api = PhoneFixtureAPI()
        await api.pauseLogin()
        let store = try await PhoneFixture.account(storage: fixture, api: api)
        let request = Task { await store.signIn(username: "fixture", password: "not-a-real-password") }
        while !(await api.loginWaiting) { await Task.yield() }
        request.cancel(); await api.resumeLogin(); await request.value
        #expect(store.user == nil && store.hasPendingRevocation)
        let record = try fixture.vault.read(HomeAccountRecord.self, key: "phone-home-session")
        #expect(record?.account == nil && record?.pendingRevocation != nil)
    }
    @Test func unconfirmedRefreshIsNotAutomaticallyReplayedAfterRestart() async throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let api = PhoneFixtureAPI()
        let store = try await PhoneFixture.account(storage: fixture, api: api)
        await store.signIn(username: "fixture", password: "not-a-real-password")
        await api.failRefresh(true)
        await store.refresh()
        #expect(store.statusLabel == "Sign in again" && store.user == nil)
        let restarted = PhoneHomeStore(vault: fixture.vault, apiFactory: { _ in api })
        await restarted.restore()
        await restarted.refresh()
        #expect(await api.refreshCount == 1)
        #expect(restarted.statusLabel == "Sign in again")
    }
    @Test func addressesAndSearchQueriesDoNotTurnUnsafeSchemesIntoNavigation() {
        #expect(PhoneAddressResolver.directURL("https://example.com/path")?.scheme == "https")
        #expect(PhoneAddressResolver.directURL("example.com/path")?.host == "example.com")
        #expect(PhoneAddressResolver.directURL("javascript:alert(1)") == nil)
        #expect(PhoneSearchProvider.google.url(for: "C++")?.absoluteString.contains("C%2B%2B") == true)
    }
    @Test func requestingAnotherLayoutNeverReplaysFormsOrDiscardsUnknownEdits() {
        #expect(PhonePageActionPolicy.canChangeLayout(isLoading: false, safeGET: true, dirty: false, known: true))
        #expect(!PhonePageActionPolicy.canChangeLayout(isLoading: true, safeGET: true, dirty: false, known: true))
        #expect(!PhonePageActionPolicy.canChangeLayout(isLoading: false, safeGET: false, dirty: false, known: true))
        #expect(!PhonePageActionPolicy.canChangeLayout(isLoading: false, safeGET: true, dirty: true, known: true))
        #expect(!PhonePageActionPolicy.canChangeLayout(isLoading: false, safeGET: true, dirty: false, known: false))
    }
    @Test func oldSessionsWithoutADesktopPreferenceStillDecode() throws {
        let id = UUID()
        let json = "{\"id\":\"\(id)\",\"title\":\"Saved page\",\"url\":\"https://example.com\",\"isPinned\":true,\"scrollX\":0,\"scrollY\":420}"
        let old = try JSONDecoder().decode(PhoneSavedTab.self, from: Data(json.utf8))
        #expect(old.id == id && old.isPinned && old.scrollY == 420)
        #expect(old.requestsDesktopSite == nil)
    }
    @Test func desktopPreferenceRoundTripRetainsTabIdentityAndScroll() throws {
        let tab = PhoneBrowserTab(title: "Saved page", url: "https://example.com", isPinned: true)
        tab.requestsDesktopSite = true; tab.scroll = CGPoint(x: 0, y: 321)
        let saved = try JSONDecoder().decode(PhoneSavedTab.self, from: JSONEncoder().encode(tab.saved))
        #expect(saved.id == tab.id && saved.isPinned && saved.scrollY == 321 && saved.requestsDesktopSite == true)
    }
    @Test func legacyProfileRetainsTheExistingWebsiteContainer() {
        let legacy = PhoneWebsiteDataStores(profileID: nil)
        #expect(legacy.regular === WKWebsiteDataStore.default())
        #expect(legacy.regular.identifier == nil && legacy.regular.isPersistent)
        #expect(legacy.privateBrowsing.identifier == nil && !legacy.privateBrowsing.isPersistent)
    }
    @Test func profileLibrariesIsolateSitesTabsVisibilityAndDeletionIntents() throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let legacy = PhoneLibraryStore(vault: fixture.vault)
        legacy.toggleBookmark(title: "Original", url: "https://legacy.example/")
        let legacyURL = try fixture.vault.recordURL(for: "phone-sites-v1")
        let legacyBytes = try Data(contentsOf: legacyURL)
        let firstID = UUID(), secondID = UUID()
        let first = PhoneLibraryStore(vault: fixture.vault.scopedProfile(firstID))
        let second = PhoneLibraryStore(vault: fixture.vault.scopedProfile(secondID))
        #expect(first.bookmarks.isEmpty && second.bookmarks.isEmpty)
        first.toggleBookmark(title: "First", url: "https://first.example/")
        first.record(title: "First history", url: "https://first.example/article")
        first.setVisibility(host: "first.example", allowed: false)
        let firstTab = PhoneSavedTab(id: UUID(), title: "First tab", url: "https://first.example/form", isPinned: true, scrollY: 230)
        first.saveSession(.init(tabs: [firstTab], selection: firstTab.id))
        second.toggleBookmark(title: "Second", url: "https://second.example/")
        second.record(title: "Second history", url: "https://second.example/article")
        let secondTab = PhoneSavedTab(id: UUID(), title: "Second tab", url: "https://second.example/", isPinned: false)
        second.saveSession(.init(tabs: [secondTab], selection: secondTab.id))
        #expect(!first.canRead("https://sub.first.example/") && second.canRead("https://sub.first.example/"))
        first.removeBookmark(try #require(first.bookmarks.first).id)
        first.clearHistory()
        #expect(!first.syncDeletionIntents.isEmpty && second.syncDeletionIntents.isEmpty)
        let restoredFirst = PhoneLibraryStore(vault: fixture.vault.scopedProfile(firstID))
        let restoredSecond = PhoneLibraryStore(vault: fixture.vault.scopedProfile(secondID))
        #expect(restoredFirst.bookmarks.isEmpty && restoredFirst.history.isEmpty)
        #expect(restoredFirst.restoreSession()?.tabs.first?.id == firstTab.id)
        #expect(restoredFirst.restoreSession()?.tabs.first?.scrollY == 230)
        #expect(restoredFirst.blockedDomains == ["first.example"])
        #expect(restoredFirst.syncDeletionIntents == first.syncDeletionIntents)
        #expect(restoredSecond.bookmarks.map(\.title) == ["Second"] && restoredSecond.history.map(\.title) == ["Second history"])
        #expect(restoredSecond.restoreSession()?.selection == secondTab.id)
        #expect(restoredSecond.blockedDomains.isEmpty && restoredSecond.syncDeletionIntents.isEmpty)
        #expect(try Data(contentsOf: legacyURL) == legacyBytes)
        #expect(PhoneLibraryStore(vault: fixture.vault).bookmarks.map(\.title) == ["Original"])
    }
    @Test func movingEncryptedSitesBetweenProfilesFailsClosed() throws {
        let fixture = try PhoneFixture.storage()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = PhoneLibraryStore(vault: fixture.vault)
        let firstVault = fixture.vault.scopedProfile(UUID()), secondVault = fixture.vault.scopedProfile(UUID())
        let first = PhoneLibraryStore(vault: firstVault)
        first.toggleBookmark(title: "First only", url: "https://first.example/")
        let bytes = try Data(contentsOf: firstVault.recordURL(for: "phone-sites-v1"))
        let secondURL = try secondVault.recordURL(for: "phone-sites-v1")
        try FileManager.default.createDirectory(at: secondURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: secondURL)
        let second = PhoneLibraryStore(vault: secondVault)
        #expect(!second.storageAvailable && second.storageError != nil && second.bookmarks.isEmpty)
        second.toggleBookmark(title: "Replacement", url: "https://second.example/")
        #expect(try Data(contentsOf: secondURL) == bytes)
        #expect(first.bookmarks.map(\.title) == ["First only"])
    }
    @Test func profileSearchRestoreAndMemoryPreferencesUseOnlyTheirInjectedDefaults() throws {
        let firstName = "atlas.phone.fixture." + UUID().uuidString
        let secondName = "atlas.phone.fixture." + UUID().uuidString
        let first = try #require(UserDefaults(suiteName: firstName)), second = try #require(UserDefaults(suiteName: secondName))
        defer { first.removePersistentDomain(forName: firstName); second.removePersistentDomain(forName: secondName) }
        first.set("DuckDuckGo", forKey: "searchProvider"); first.set(false, forKey: "restoreTabs")
        first.set(false, forKey: PhoneResourceSaverPreferences.enabledKey); first.set(60, forKey: PhoneResourceSaverPreferences.inactiveMinutesKey)
        let a = PhoneBrowserPreferences(defaults: first), b = PhoneBrowserPreferences(defaults: second)
        #expect(a.searchProvider == .duckDuckGo && !a.restoreTabs && !a.resourceSaverEnabled && a.inactiveMinutes == 60)
        #expect(b.searchProvider == .google && b.restoreTabs && b.resourceSaverEnabled && b.inactiveMinutes == 15)
        #expect(PhoneAddressResolver.resolve("profile fixture", provider: a.searchProvider)?.host == "duckduckgo.com")
        #expect(PhoneAddressResolver.resolve("profile fixture", provider: b.searchProvider)?.host == "www.google.com")
        first.set(999, forKey: PhoneResourceSaverPreferences.inactiveMinutesKey)
        #expect(a.inactiveMinutes == PhoneResourceSaverPreferences.defaultMinutes)
    }
    @Test func tabSearchMatchesTitleAndURLWithoutCombiningOtherTabCollections() {
        let first = PhoneBrowserTab(title: "Résumé planning", url: "https://work.example/projects")
        let second = PhoneBrowserTab(title: "Recipes", url: "https://food.example/soup")
        let privateTab = PhoneBrowserTab(title: "Private résumé", url: "https://private.example/")
        #expect(PhoneTabSearch.filter([first, second], query: "  RESUME  work.example ").map(\.id) == [first.id])
        #expect(PhoneTabSearch.filter([first, second], query: "food").map(\.id) == [second.id])
        #expect(PhoneTabSearch.filter([first, second], query: "private").isEmpty)
        #expect(PhoneTabSearch.filter([privateTab], query: "resume").map(\.id) == [privateTab.id])
        #expect(PhoneTabSearch.filter([first, second], query: " \n ").map(\.id) == [first.id, second.id])
    }
    @Test func delayedNativeSearchBindingsCannotEnterAnotherPrivacySpace() {
        let search = PhoneTabSearchSession(privateMode: false)
        let oldText = search.textBinding(for: false), oldPresentation = search.presentationBinding(for: false)
        oldPresentation.wrappedValue = true; oldText.wrappedValue = "missing-fixture"
        search.switchMode(true)
        oldText.wrappedValue = "E"; oldPresentation.wrappedValue = true
        #expect(search.text.isEmpty && !search.isPresented && search.privateMode)
        let privateText = search.textBinding(for: true), privatePresentation = search.presentationBinding(for: true)
        // A late text callback must also be ignored before the new native
        // search controller begins editing, even if it has a new binding.
        privateText.wrappedValue = "E"
        #expect(search.text.isEmpty)
        privatePresentation.wrappedValue = true; privateText.wrappedValue = "private query"
        #expect(search.text == "private query" && search.isPresented)
        search.endEditing()
        privateText.wrappedValue = "late composition"; privatePresentation.wrappedValue = true
        #expect(search.text.isEmpty && !search.isPresented)
    }
    @Test func profilesKeepPersistentAndPrivateWebsiteCookiesSeparate() async throws {
        let firstID = UUID(), secondID = UUID()
        var first: PhoneWebsiteDataStores? = autoreleasepool { PhoneWebsiteDataStores(profileID: firstID) }
        var second: PhoneWebsiteDataStores? = autoreleasepool { PhoneWebsiteDataStores(profileID: secondID) }
        #expect(first?.regular.identifier == firstID && second?.regular.identifier == secondID)
        func cookie(_ value: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.domain: "atlas-profile-fixture.invalid", .path: "/", .name: "profile-isolation", .value: value,
                .secure: "TRUE", .expires: Date().addingTimeInterval(3600)]))
        }
        await first!.regular.httpCookieStore.setCookie(try cookie("first-regular"))
        await second!.regular.httpCookieStore.setCookie(try cookie("second-regular"))
        await first!.privateBrowsing.httpCookieStore.setCookie(try cookie("first-private"))
        await second!.privateBrowsing.httpCookieStore.setCookie(try cookie("second-private"))
        func values(_ data: WKWebsiteDataStore) async -> [String] {
            await data.httpCookieStore.allCookies().filter { $0.name == "profile-isolation" }.map(\.value)
        }
        #expect(await values(first!.regular) == ["first-regular"])
        #expect(await values(second!.regular) == ["second-regular"])
        #expect(await values(first!.privateBrowsing) == ["first-private"])
        #expect(await values(second!.privateBrowsing) == ["second-private"])
        var reopenedFirst: PhoneWebsiteDataStores? = autoreleasepool { PhoneWebsiteDataStores(profileID: firstID) }
        #expect(await values(reopenedFirst!.regular) == ["first-regular"])
        first!.resetPrivateBrowsing()
        #expect(await values(first!.privateBrowsing).isEmpty)
        #expect(await values(second!.privateBrowsing) == ["second-private"])
        first = nil; second = nil; reopenedFirst = nil
        await Task.yield()
        // Only freshly generated fixture stores are removed. The legacy
        // default store is inspected for identity and is never read or cleared.
        try await WKWebsiteDataStore.remove(forIdentifier: firstID)
        try await WKWebsiteDataStore.remove(forIdentifier: secondID)
    }
}

private enum PhoneFixture {
    struct Storage { let directory: URL; let keys: MemoryVaultKeyStore; let vault: EncryptedVault }
    @MainActor static func storage() throws -> Storage {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ctos-phone-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys = MemoryVaultKeyStore()
        return Storage(directory: directory, keys: keys, vault: EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: keys))
    }
    static func response(rotated: Bool = false) -> HomeAuthResponse {
        .init(user: .init(id: "fixture-user", username: "fixture", displayName: "Fixture", role: .member, scopes: ["browser:session"]),
              session: .init(id: "fixture-session", accessToken: String(repeating: rotated ? "b" : "a", count: 64),
                accessExpiresAt: Date().addingTimeInterval(500), refreshToken: String(repeating: rotated ? "d" : "c", count: 64), refreshExpiresAt: Date().addingTimeInterval(10_000)))
    }
    @MainActor static func account(storage: Storage, api: PhoneFixtureAPI) async throws -> PhoneHomeStore {
        let endpoint = try HomeEndpoint(url: URL(string: "https://home.local:8790")!, certificateSHA256: String(repeating: "a", count: 64))
        let url = storage.directory.appendingPathComponent("public-profile.json")
        try JSONEncoder().encode(HomeConnectionProfile(endpoint: endpoint)).write(to: url)
        let store = PhoneHomeStore(vault: storage.vault, apiFactory: { _ in api })
        try await store.importConnectionProfile(from: url)
        return store
    }
}
private actor PhoneFixtureAPI: HomeAccountAPI {
    private(set) var refreshCount = 0
    private(set) var lastUsername: String?
    private(set) var lastDeviceName: String?
    private var logoutFails = false, refreshFails = false
    private var pausesLogin = false
    private var loginGate: CheckedContinuation<Void, Never>?
    var loginWaiting: Bool { loginGate != nil }
    func pauseLogin() { pausesLogin = true }
    func resumeLogin() { loginGate?.resume(); loginGate = nil }
    func failLogout(_ value: Bool) { logoutFails = value }
    func failRefresh(_ value: Bool) { refreshFails = value }
    func checkHealth() async throws {}
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        lastUsername = username
        lastDeviceName = deviceName
        if pausesLogin { await withCheckedContinuation { loginGate = $0 } }
        return PhoneFixture.response()
    }
    func register(inviteToken: String, username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse { throw HomeAccountError.forbidden }
    func me(accessToken: String) async throws -> HomeSessionInfo { throw HomeAccountError.unauthorized }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse { refreshCount += 1; if refreshFails { throw HomeAccountError.offline }; return PhoneFixture.response(rotated: true) }
    func logout(refreshToken: String) async throws { if logoutFails { throw HomeAccountError.offline } }
}
