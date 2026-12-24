import Foundation
import Testing
import ChromiumBridge
@testable import Atlas

@Suite("Chromium profile binding", .serialized)
@MainActor struct ChromiumProfileTests {
    @Test("Only legacy or UUID identifiers can name website storage")
    func identifiers() {
        let identifier = UUID()
        #expect(ChromiumProfileEngine.canonicalIdentifier("") == "")
        #expect(ChromiumProfileEngine.canonicalIdentifier(identifier.uuidString) == identifier.uuidString.lowercased())
        for invalid in ["default", "../Default", "/tmp/profile", " \(identifier.uuidString)", "\(identifier.uuidString)/child"] {
            #expect(ChromiumProfileEngine.canonicalIdentifier(invalid) == nil)
            let view = ChromiumProfileEngine.makeView(profileIdentifier: invalid, isPrivate: false)
            #expect(view.profileIdentifier == invalid && !view.browserReady)
        }
    }

    @Test("Default construction preserves legacy identity; private views retain their profile tag")
    func nativeConfiguration() {
        let identifier = UUID().uuidString
        let legacy = NCChromiumView(frame: .zero)
        let normal = ChromiumProfileEngine.makeView(profileIdentifier: identifier, isPrivate: false)
        let ephemeral = ChromiumProfileEngine.makeView(profileIdentifier: identifier, isPrivate: true)
        #expect(legacy.profileIdentifier.isEmpty && !legacy.privateBrowsing)
        #expect(normal.profileIdentifier == identifier.lowercased() && !normal.privateBrowsing)
        #expect(ephemeral.profileIdentifier == normal.profileIdentifier && ephemeral.privateBrowsing)
        #expect(!normal.browserReady && !ephemeral.browserReady)
    }

    @Test("A window keeps its profile when a tab creates a replacement browser")
    func windowBinding() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-engine-profile-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryStore(directory: directory.appendingPathComponent("library"),
            vault: EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore()))
        let identifier = UUID().uuidString.lowercased()
        let browser = BrowserStore(profileIdentifier: identifier, restoreSession: false, library: library)
        defer { browser.closeWindow() }
        let tab = browser.newTab(url: "https://synthetic-profile.example/")
        let original = browser.engine(for: tab)
        #expect(original.profileIdentifier == identifier)
        original.close(); tab.webView = nil; tab.isSleeping = true
        let replacement = browser.engine(for: tab)
        #expect(replacement !== original && replacement.profileIdentifier == identifier && replacement.pageURL == tab.url)
    }

    @Test("A popup cannot cross the window's profile or private boundary")
    func popupAdoption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Atlas-popup-profile-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryStore(directory: directory.appendingPathComponent("library"),
            vault: EncryptedVault(directory: directory.appendingPathComponent("vault"), keyStore: MemoryVaultKeyStore()))
        let identifier = UUID().uuidString.lowercased()
        let browser = BrowserStore(profileIdentifier: identifier, restoreSession: false, library: library)
        defer { browser.closeWindow() }
        let parent = browser.engine(for: browser.newTab(url: "https://synthetic-opener.example/"))
        let baseline = browser.tabs.count
        for popup in [ChromiumProfileEngine.makeView(profileIdentifier: UUID().uuidString, isPrivate: false),
                      ChromiumProfileEngine.makeView(profileIdentifier: identifier, isPrivate: true)] {
            browser.chromiumView(parent, didCreatePopup: popup)
            #expect(browser.tabs.count == baseline)
        }
        let child = ChromiumProfileEngine.makeView(profileIdentifier: identifier, isPrivate: false)
        child.loadURL("about:blank")
        browser.chromiumView(parent, didCreatePopup: child)
        #expect(browser.tabs.count == baseline + 1 && browser.selectedTab.webView === child)
        #expect(browser.selectedTab.url == "about:blank")
        browser.chromiumViewDidClosePopup(child)
        #expect(browser.tabs.count == baseline && browser.tabs.contains { $0.webView === parent })
    }
}
