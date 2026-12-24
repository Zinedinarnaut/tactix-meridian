import SwiftUI
import ChromiumBridge
import Darwin

struct AtlasApp: App {
    @NSApplicationDelegateAdaptor(AtlasAppDelegate.self) private var appDelegate
    @StateObject private var commandTarget = BrowserCommandTarget.shared

    init() {
        // main.swift has already configured the network route. Start the
        // asynchronous XPC handshake while SwiftUI builds the first window.
        // The launch delegate reuses that session and handles failure there.
        if Bundle.main.object(forInfoDictionaryKey: "AtlasBrowserProcess") as? String == "XPC" {
            _ = NCChromiumRuntime.start()
        }
    }

    var body: some Scene {
        let isBrowser = commandTarget.browserIsKey
        // All scenes must replace the same File menu group. Otherwise a sibling
        // window can restore AppKit's default Close command over Close Tab.
        Group {
            WindowGroup("TACTIX Meridian", id: "browser", for: BrowserWindowRequest.self) { request in
                ProfileBrowserWindow(profileID: request.wrappedValue?.profileID ?? BrowserProfile.legacyID,
                                     initialSettings: Binding(get: { request.wrappedValue?.initialSettings },
                                                              set: { request.wrappedValue?.initialSettings = $0 }),
                                     opensDot: Binding(get: { request.wrappedValue?.opensDot }, set: { request.wrappedValue?.opensDot = $0 }))
            }
                .windowStyle(.hiddenTitleBar).defaultSize(width: 1380, height: 900)
                .handlesExternalEvents(matching: ["*"])
            WindowGroup("TACTIX Meridian · Private Browsing", id: "private", for: BrowserWindowRequest.self) { id in ProfileBrowserWindow(profileID: id.wrappedValue?.profileID ?? BrowserProfile.legacyID, isPrivate: true) }
                .windowStyle(.hiddenTitleBar).defaultSize(width: 1280, height: 860)
                .handlesExternalEvents(matching: [])
            WindowGroup("Relay", id: "relay") { RelayWindow() }
                .windowStyle(.hiddenTitleBar).defaultSize(width: 1200, height: 820)
                .handlesExternalEvents(matching: [])
            WindowGroup("Account", id: "atlas-account", for: UUID.self) { profile in
                AtlasAccountWindow(profileID: profile.wrappedValue)
            }
            .windowStyle(.hiddenTitleBar).defaultSize(width: 476, height: 680)
            .handlesExternalEvents(matching: [])
            WindowGroup("Private Home", id: "atlas-home", for: UUID.self) { profile in
                AtlasAccountWindow(profileID: profile.wrappedValue, privateHome: true)
            }
            .windowStyle(.hiddenTitleBar).defaultSize(width: 476, height: 680)
            .handlesExternalEvents(matching: [])
        }
        .commands { BrowserCommands(browserIsKey: isBrowser, canOpenWhiteboard: commandTarget.regularBrowserIsKey) }
    }
}

final class AtlasAppDelegate: NSObject, NSApplicationDelegate {
    private var isTerminating = false
    private var terminationSignal: DispatchSourceSignal?
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Development updates use SIGTERM. Route it through the same acknowledged
        // Chromium shutdown as Quit instead of dropping pending cookie writes.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // terminateLater enters AppKit's modal run loop. Leave the serial
            // main dispatch handler before termination so async shutdown/reply
            // blocks on that same queue can run inside the modal loop.
            RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
                NSApp.terminate(nil)
            }
        }
        source.resume(); terminationSignal = source
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        #if !ATLAS_ISOLATION_TEST && !ATLAS_BENCHMARK
        MacUpdateStore.shared.start()
        #endif
        if !NCChromiumRuntime.start() {
            let alert = NSAlert(); alert.messageText = "Chromium couldn't start"; alert.informativeText = "Rebuild with script/build_and_run.sh to restore the Chromium runtime."; alert.runModal()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        NCChromiumRuntime.shutdown()
        AtlasMesh.current.stop()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        let profiles = BrowserProfileResources.allCached
        for profile in profiles { profile.flushDesk() }
        let archiveFailed = profiles.map { $0.dot.prepareForQuit() }.contains(false)
        let sessionFailed = profiles.map { BrowserStore.prepareSessionsForQuit(in: $0.library) }.contains(false)
        if sessionFailed || archiveFailed || profiles.contains(where: { $0.deskHasUnsavedChanges }) {
            let alert = NSAlert()
            alert.messageText = sessionFailed ? "TACTIX Meridian couldn’t save all your tabs" :
                archiveFailed ? "Some changes, including Dot messages, couldn’t be saved" :
                "Some board or notebook changes couldn’t be saved"
            alert.informativeText = "If you quit now, you’ll lose the unsaved changes."
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                for profile in profiles {
                    BrowserStore.cancelSessionsQuit(in: profile.library)
                    profile.dot.cancelQuit()
                }
                return .terminateCancel
            }
        }
        isTerminating = true
        let rotations = BrowserProfileResources.allCached.compactMap { $0.account.prepareForQuit() }
        if rotations.isEmpty {
            finishQuit(sender)
        } else {
            Task { @MainActor in
                for rotation in rotations { await rotation.value }
                finishQuit(sender)
            }
        }
        return .terminateLater
    }
    private func finishQuit(_ sender: NSApplication) {
        NCChromiumRuntime.shutdown { clean in
            self.isTerminating = false
            if !clean {
                MainActor.assumeIsolated {
                    for profile in BrowserProfileResources.allCached {
                        BrowserStore.cancelSessionsQuit(in: profile.library)
                        profile.account.cancelQuit()
                        profile.dot.cancelQuit()
                    }
                }
            }
            sender.reply(toApplicationShouldTerminate: clean)
            if !clean {
                let alert = NSAlert()
                alert.messageText = "TACTIX Meridian couldn't finish closing"
                alert.informativeText = "Your saved browsing data is preserved. Try quitting again after your pages finish closing."
                alert.runModal()
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor struct BrowserCommands: Commands {
    let browserIsKey: Bool
    @FocusedValue(\.relayFocus) private var focusRelay
    let canOpenWhiteboard: Bool
    private let target = BrowserCommandTarget.shared
    private var browser: BrowserStore? { target.browser(in: NSApp.keyWindow) }
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About TACTIX Meridian") { PublisherCredit.showAbout() }
        }
        #if !ATLAS_ISOLATION_TEST && !ATLAS_BENCHMARK
        CommandGroup(after: .appInfo) { MacCheckForUpdatesButton() }
        #endif
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                guard NSApp.keyWindow?.sheetParent == nil, NSApp.keyWindow?.attachedSheet == nil else { return }
                target.presentSettings(from: browser, using: openWindow)
            }.keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { browser?.newTab() }.keyboardShortcut("t")
            Button("New Window") { openWindow(id: "browser", value: BrowserWindowRequest(profileID: UUID(uuidString: browser?.profileIdentifier ?? "") ?? BrowserProfile.legacyID)) }.keyboardShortcut("n")
            Button("New Relay Window") { openWindow(id: "relay") }
            Button("New Private Window") { openWindow(id: "private", value: BrowserWindowRequest(profileID: UUID(uuidString: browser?.profileIdentifier ?? "") ?? BrowserProfile.legacyID)) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Open Location…") {
                if let focusRelay { focusRelay() } else { browser?.addressFocusToken += 1 }
            }.keyboardShortcut("l")
            Button("Reopen Closed Tab") { browser?.reopenClosedTab() }.keyboardShortcut("t", modifiers: [.command, .shift])
        }
        // AppKit's default Close command occupies ⌘W in the save group.
        // Adding another ⌘W to the new-item group silently loses the shortcut.
        CommandGroup(replacing: .saveItem) {
            Button(browserIsKey ? "Close Tab" : "Close Window") {
                target.closeItem(in: NSApp.keyWindow)
            }.keyboardShortcut("w")
            if browserIsKey {
                Button("Close Window") {
                    guard let window = NSApp.keyWindow, target.browser(in: window) != nil else { return }
                    window.performClose(nil)
                }.keyboardShortcut("w", modifiers: [.command, .shift])
            }
            Button("Close All Windows") {
                guard NSApp.keyWindow?.sheetParent == nil else { return }
                for window in NSApp.orderedWindows where window.canBecomeMain && window.attachedSheet == nil {
                    window.performClose(nil)
                }
            }.keyboardShortcut("w", modifiers: [.command, .option])
        }
        CommandMenu("Workspace") {
            Button("Open Workspace") { browser?.runDesk(.workspace) }.disabled(!canOpenWhiteboard)
            Button("Open Dot") { browser?.runDesk(.dot) }
                .keyboardShortcut("d", modifiers: [.command, .option, .shift]).disabled(!canOpenWhiteboard)
            Button("Open Whiteboard") { browser?.openWhiteboard() }
                .keyboardShortcut("b", modifiers: [.command, .option]).disabled(!canOpenWhiteboard)
            Button("Command Palette…") { browser?.runDesk(.palette) }.keyboardShortcut("k").disabled(!browserIsKey)
            Button("Split Screen…") { browser?.runDesk(.split) }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(!browserIsKey)
            if canOpenWhiteboard {
                Divider()
                Button("Corkboard") { browser?.runDesk(.corkboard) }
                Button("Notebook") { browser?.runDesk(.notebook) }
                Button("Mind Map") { browser?.runDesk(.mindMap) }
                Divider()
                Button("Clip Webpage…") { browser?.runDesk(.clip) }.keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Focus Timer…") { browser?.runDesk(.timer) }
                Button("Clipboard History") { browser?.runDesk(.clipboard) }.keyboardShortcut("v", modifiers: [.command, .control])
                Button("Smart History") { browser?.runDesk(.history) }.keyboardShortcut("h", modifiers: [.command, .option, .shift])
            }
        }
        CommandMenu("Tab") {
            Button("Next Tab") { browser?.selectNext(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { browser?.selectNext(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Move Tab Left") { browser?.moveSelectedTab(by: -1) }.disabled(!browserIsKey)
            Button("Move Tab Right") { browser?.moveSelectedTab(by: 1) }.disabled(!browserIsKey)
            Button("Search Tabs…") { browser?.showTabSearch = true }.keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandMenu("Navigate") {
            Button("Back") { browser?.selectedTab.webView?.goBack() }.keyboardShortcut("[")
            Button("Forward") { browser?.selectedTab.webView?.goForward() }.keyboardShortcut("]")
            Button("Reload Page") { browser?.selectedTab.webView?.reload() }.keyboardShortcut("r")
            Button("New Tab Page") { browser?.home() }.keyboardShortcut("h", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Page…") {
                if let browser, browser.selectedTab.isWebsite { browser.showFind = true }
            }.keyboardShortcut("f")
        }
        CommandGroup(after: .toolbar) {
            Button("Ask Dot") { browser?.runDesk(.ask) }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Show Sidebar") { browser?.showLibrary.toggle() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Zoom In") { browser?.selectedTab.webView?.zoomLevel += 0.5 }.keyboardShortcut("+")
            Button("Zoom Out") { browser?.selectedTab.webView?.zoomLevel -= 0.5 }.keyboardShortcut("-")
            Button("Actual Size") { browser?.selectedTab.webView?.zoomLevel = 0 }.keyboardShortcut("0")
        }
        CommandMenu("Bookmarks") {
            Button("Bookmark This Tab") { browser?.toggleBookmark() }.keyboardShortcut("d")
            Button("Show Bookmarks") { browser?.librarySection = .bookmarks; browser?.showLibrary = true }.keyboardShortcut("b", modifiers: [.command, .shift])
        }
        CommandMenu("History") {
            Button("Show History") { browser?.librarySection = .history; browser?.showLibrary = true }.keyboardShortcut("y")
            Button("Downloads") { browser?.showDownloads.toggle() }.keyboardShortcut("j", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { browser?.selectedTab.webView?.printPage() }.keyboardShortcut("p")
        }
        CommandMenu("Develop") {
            Button("Show Web Inspector") { browser?.selectedTab.webView?.showDeveloperTools() }.keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}
