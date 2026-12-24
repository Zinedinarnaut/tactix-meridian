import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot tab and presentation", .serialized)
struct DotPageTests {
    @Test func proposesActionsWithoutSendingTheDraft() {
        #expect(DotIntent.proposal(for: "Remind me in 30 minutes") == .schedule)
        #expect(DotIntent.proposal(for: "Remember that I prefer Swift examples") == .memory)
        #expect(DotIntent.proposal(for: "Watch this GitHub repository") == .cloud)
        #expect(DotIntent.proposal(for: "How do I save a task?") == nil)
    }

    @Test func nativeTabIsReusedWithoutPollutingSessionOrPrivateWindows() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = LibraryStore(directory: f.temp, vault: f.vault)
        let browser = BrowserStore(restoreSession: false, library: library)
        let other = BrowserStore(isPrivate: true, library: library)
        defer { browser.closeWindow(); other.closeWindow() }
        browser.navigateToURL("https://example.org/")
        let site = browser.selection
        browser.runDesk(.dot)
        let id = browser.selection
        #expect(id != site && browser.selectedTab.internalPage == .dot)
        browser.dotDraft.text = "Keep this draft"
        browser.select(site)
        browser.runDesk(.dot)
        #expect(browser.dotDraft.text == "Keep this draft" && browser.selection == id)
        #expect(library.restoreSession()?.tabs.map(\.id) == [site])
        browser.closeTab(id)
        #expect(browser.dotDraft.text.isEmpty)
        other.runDesk(.dot)
        #expect(other.tabs.count == 1 && other.selectedTab.internalPage == nil)
        #expect(!PaletteSearch.commands("Dot", isPrivate: true, website: false).contains(.dot))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderDot() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault, runner: { request, _, _ in
            .init(text: "The project has **three active branches** and a [new release](https://example.org/).\n\nI’d start with the release notes and check whether the browser API changed.")
        })
        dot.start(assistant: f.store)
        let library = LibraryStore(directory: f.temp, vault: f.vault)
        let browser = BrowserStore(restoreSession: false, library: library)
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        defer { browser.closeWindow(); dot.stop() }
        let page = DotPage(dot: dot, cloud: cloud, store: browser, assistant: f.store, notebook: .init(vault: f.vault))
        let view = NSHostingView(rootView: page)
        view.appearance = NSAppearance(named: .aqua)
        view.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1230, height: 866), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (name,width,height) in [("start",1230,866), ("conversation",1230,760), ("compact",860,528), ("short",960,482), ("inline-schedule",1110,750)] {
            if name == "inline-schedule" {
                let draft = browser.dotDraft
                #expect(draft.actions.handle("Remind me in 15 minutes to check the build", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
                try await f.wait { !draft.actions.busy }
                #expect(draft.actions.proposal?.title == "check the build")
                #expect(dot.jobs.isEmpty)
            }
            if name == "conversation" {
                for _ in 0..<3 {
                    #expect(dot.send("What changed in this project?"))
                    try await f.wait { !dot.isRunning }
                }
            }
            window.setContentSize(NSSize(width: width, height: height))
            try await Task.sleep(for: .milliseconds(320))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dot-\(name).png"))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderToolsLibrary() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        let draft = DotDraft()
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Docs/Examples/StudyKit.json")
        try dot.additions.install(DotPlugin.decode(Data(contentsOf: sample)))
        for tab in DotLibraryTab.allCases {
            let view = NSHostingView(rootView: ScrollView {
                DotLibraryView(dot: dot, draft: draft, tab: tab, openChat: {}).padding(18)
            }.background(AtlasTheme.canvas).dotAppearance(dot).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 552, height: 495),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(190))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dot-tools-\(tab.rawValue).png"))
        }
    }
}
