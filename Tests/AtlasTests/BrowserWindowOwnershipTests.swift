import AppKit
import SwiftUI
import Testing
@testable import Atlas

@Suite("Stable browser window ownership", .serialized)
@MainActor struct BrowserWindowOwnershipTests {
    @Test("Close follows the receiving window even with no SwiftUI focus or a private profile")
    func closeTargetsItsWindow() {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-menu-" + UUID().uuidString)
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: directory, vault: vault)
        let normal = BrowserStore(restoreSession: false, library: library)
        let other = BrowserStore(isPrivate: true, restoreSession: false, library: library)
        let windows = (0..<3).map { _ in
            NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                     styleMask: [.borderless], backing: .buffered, defer: true)
        }
        defer {
            normal.closeWindow()
            other.closeWindow()
            try? FileManager.default.removeItem(at: directory)
        }
        normal.browserWindow = windows[0]
        other.browserWindow = windows[1]
        let normalFirst = normal.selection
        let otherFirst = other.selection
        let normalLast = normal.newTab().id
        other.newTab()
        let target = BrowserCommandTarget.shared
        #expect(target.browser(in: nil) == nil)
        #expect(target.browser(in: windows[2]) == nil)
        target.closeItem(in: nil)
        target.closeItem(in: windows[1])
        #expect(other.tabs.map(\.id) == [otherFirst])
        #expect(normal.tabs.map(\.id) == [normalFirst, normalLast])
        normal.browserWindow = windows[2]
        #expect(target.browser(in: windows[0]) == nil)
        #expect(target.browser(in: windows[2]) === normal)
        target.closeItem(in: windows[2])
        #expect(normal.tabs.map(\.id) == [normalFirst])
        #expect(other.tabs.map(\.id) == [otherFirst])
        other.closeWindow()
        #expect(target.browser(in: windows[1]) == nil)
    }

    @Test("External web links use normal browser tabs and leave callbacks alone")
    func externalWebLinksUseNormalTabs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-external-link-" + UUID().uuidString)
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: directory, vault: vault)
        let normal = BrowserStore(restoreSession: false, library: library)
        let privateWindow = BrowserStore(isPrivate: true, restoreSession: false, library: library)
        defer {
            normal.closeWindow()
            privateWindow.closeWindow()
            try? FileManager.default.removeItem(at: directory)
        }

        let initialTab = normal.selection
        let callback = try #require(URL(string: "atlas-auth://google/callback"))
        let invalidWebLink = try #require(URL(string: "https:missing-host"))
        normal.openExternalLink(callback)
        normal.openExternalLink(invalidWebLink)
        normal.openExternalLink(try #require(URL(string: "https://user@example.invalid/")))
        #expect(normal.tabs.count == 1 && normal.selectedTab.isHome)

        let first = try #require(URL(string: "https://external.invalid/path?q=a%2Fb#section"))
        let second = try #require(URL(string: "http://example.invalid:8080/path"))
        normal.openExternalLink(first)
        #expect(normal.selection == initialTab && normal.selectedTab.url == first.absoluteString)
        normal.openExternalLink(second)
        #expect(normal.tabs.map(\.url) == [first.absoluteString, second.absoluteString])
        #expect(normal.selectedTab.url == second.absoluteString)

        privateWindow.openExternalLink(first)
        #expect(privateWindow.tabs.count == 1 && privateWindow.selectedTab.isHome)
    }

    @Test("Finder HTML documents stay local and ordinary navigation cannot open files")
    func externalHTMLDocuments() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: MemoryVaultKeyStore())
        let library = LibraryStore(directory: directory, vault: vault)
        let browser = BrowserStore(restoreSession: false, library: library)
        defer {
            browser.closeWindow()
            try? FileManager.default.removeItem(at: directory)
        }
        let docs = ["a page.HTML", "two.htm", "three.xhtml", "four.xht"].map { directory.appendingPathComponent($0) }
        let text = directory.appendingPathComponent("notes.txt")
        for file in docs + [text] { try Data("test".utf8).write(to: file) }
        browser.navigateToURL(docs[0].absoluteString)
        browser.openExternalLink(text)
        browser.openExternalLink(directory.appendingPathComponent("missing.html"))
        browser.openExternalLink(try #require(URL(string: "file://other.invalid\(docs[1].path)")))
        #expect(browser.tabs.count == 1 && browser.selectedTab.isHome)
        for file in docs { browser.openExternalLink(file) }
        browser.navigate(browser.selectedTab.url)
        #expect(browser.tabs.map(\.url) == docs.map(\.absoluteString))
        #expect(!library.canRead(docs[0].absoluteString))
        #expect(MacBrowserSyncAdapter(library: library).syncSnapshot().values.isEmpty)
    }

    @Test("A launch link appends after encrypted session restoration")
    func coldLaunchWebLink() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        func library() -> LibraryStore {
            let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: keys)
            return LibraryStore(directory: directory, vault: vault)
        }
        let pinned = SavedTab(id: UUID(), url: "https://pinned.invalid/", title: "Pinned", isPinned: true)
        let original = library()
        original.saveSession(BrowserSession(tabs: [pinned], selection: pinned.id))
        #expect(original.restoreSession()?.selection == pinned.id)
        keys.isLocked = true
        let locked = library()
        let browser = BrowserStore(library: locked)
        defer {
            browser.closeWindow()
            try? FileManager.default.removeItem(at: directory)
        }
        #expect(!locked.storageAvailable)
        keys.isLocked = false
        locked.reload()
        let link = try #require(URL(string: "https://new.invalid/?q=a%2Fb#top"))
        browser.openExternalLink(link)
        #expect(browser.tabs.first?.id == pinned.id && browser.tabs.first?.isPinned == true)
        #expect(browser.selectedTab.url == link.absoluteString)
        #expect(locked.restoreSession()?.tabs.map(\.url) == [pinned.url, link.absoluteString])
    }

    @Test("Reconstructing a mounted root does not register a phantom blank window or grow its saved session")
    func repeatedViewInitializationPreservesTheSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-window-owner-" + UUID().uuidString)
        let keys = MemoryVaultKeyStore()
        let vault = EncryptedVault(directory: directory.appendingPathComponent("Encrypted"), keyStore: keys)
        let library = LibraryStore(directory: directory, vault: vault)
        let defaultsName = "atlas.window-owner-test." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        let saved = [
            SavedTab(id: UUID(), url: "https://owned.fixture/", title: "Owned fixture", isPinned: true),
            SavedTab(id: UUID(), url: "", title: "New Tab", isPinned: false),
            SavedTab(id: UUID(), url: "", title: "New Tab", isPinned: false)
        ]
        library.saveSession(BrowserSession(tabs: saved, selection: saved[1].id))
        let recorder = OwnershipRecorder()
        let factory = {
            recorder.creations += 1
            return BrowserStore(profileIdentifier: UUID().uuidString.lowercased(), restoreSession: recorder.creations == 1,
                                library: library, resourceDefaults: defaults)
        }
        defer {
            recorder.store?.closeWindow()
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: directory)
        }
        // Merely constructing a value view must not consume a restore claim or register a store.
        let first = OwnershipFixtureRoot(generation: 0, makeStore: factory, recorder: recorder)
        #expect(recorder.creations == 0)
        let host = NSHostingView(rootView: first)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        host.layoutSubtreeIfNeeded()
        let owned = try #require(recorder.store)
        #expect(recorder.creations == 1)
        #expect(owned.tabs.map(\.id) == saved.map(\.id) && owned.selection == saved[1].id)
        for generation in 1...4 {
            host.rootView = OwnershipFixtureRoot(generation: generation, makeStore: factory, recorder: recorder)
            host.layoutSubtreeIfNeeded()
            #expect(recorder.store === owned)
            #expect(recorder.creations == 1)
            owned.saveSession() // This flat-maps the real production BrowserWindows registry.
            let session = try #require(library.restoreSession())
            #expect(session.tabs.map(\.id) == saved.map(\.id))
            #expect(session.tabs.filter { $0.url.isEmpty }.count == 2)
            #expect(session.selection == saved[1].id && session.tabs.first?.isPinned == true)
        }
        withExtendedLifetime(host) {}
    }
}

@MainActor private final class OwnershipRecorder {
    var creations = 0
    var store: BrowserStore?
}

@MainActor private struct OwnershipFixtureRoot: View {
    @StateObject private var owner: BrowserWindowStoreOwner
    let generation: Int
    let recorder: OwnershipRecorder
    init(generation: Int, makeStore: @escaping @MainActor () -> BrowserStore, recorder: OwnershipRecorder) {
        self.generation = generation; self.recorder = recorder
        _owner = StateObject(wrappedValue: BrowserWindowStoreOwner(makeStore: makeStore))
    }
    var body: some View {
        recorder.store = owner.store
        return Text("Fixture generation \(generation)")
    }
}
