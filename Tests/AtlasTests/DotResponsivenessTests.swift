import SwiftUI
import Observation
import Testing
@testable import Atlas

@MainActor @Suite("Dot interaction regressions", .serialized)
struct DotResponsivenessTests {
    @Test func tokenBurstsDoNotInvalidateToolbarOrHistory() async throws {
        let fixture = try WorkspaceFixture()
        let dot = DotStore(vault: fixture.vault, runner: { _, _, emit in
            for n in 1...2000 { emit(.snapshot("word \(n)")) }
            try await Task.sleep(for: .milliseconds(120))
            return DotReply(text: "Finished **all** tokens")
        })
        defer { dot.stop(); fixture.clean() }
        dot.start(assistant: fixture.store)
        #expect(dot.send("A burst"))
        let observed = withObservationTracking {
            (dot.isRunning, dot.archivedMessages.count)
        } onChange: {
            MainActor.assumeIsolated {
                // Observation fires before the value is changed. The only
                // notification should be completion, after the preview clears.
                #expect(dot.liveMessages.isEmpty)
            }
        }
        #expect(observed.0 && observed.1 == 0)
        await Task.yield()
        try await fixture.wait { dot.liveMessages.last?.content.isEmpty == false || !dot.isRunning }
        if dot.isRunning {
            #expect(dot.progress == nil)
            #expect(dot.liveMessages.last?.content != "word 2000")
            #expect(dot.archivedMessages.isEmpty)
        }
        try await fixture.wait { !dot.isRunning }
        #expect(dot.liveMessages.isEmpty)
        #expect(dot.archivedMessages.last?.content == "Finished **all** tokens")
        #expect(dot.unread == 1)
    }

    @Test func readersAndCancellationAcrossWindows() async throws {
        let fixture = try WorkspaceFixture()
        let dot = DotStore(vault: fixture.vault, runner: { _, _, emit in
            emit(.snapshot("partial"))
            try await Task.sleep(for: .seconds(2))
            return DotReply(text: "too late")
        })
        defer { dot.stop(); fixture.clean() }
        dot.start(assistant: fixture.store)
        let a = UUID(), b = UUID()
        dot.setViewing(a, active: true)
        dot.setViewing(b, active: true)
        dot.setViewing(a, active: false)
        #expect(dot.send("Can I stop?"))
        try await fixture.wait { dot.liveMessages.last?.content == "partial" }
        dot.cancel()
        #expect(!dot.isRunning && dot.messages.isEmpty)
        #expect(dot.send("And again?"))
        dot.cancel()
        dot.setViewing(b, active: false)
        #expect(dot.liveMessages.isEmpty && dot.unread == 0)
        dot.stop()
        dot.start(assistant: fixture.store)
        #expect(dot.messages.isEmpty && !dot.isRunning)
    }

    @Test func changingReadersPersistsUnreadOnlyInBackground() async throws {
        let fixture = try WorkspaceFixture()
        let dot = DotStore(vault: fixture.vault, runner: { _, _, _ in .init(text: "answer") })
        defer { dot.stop(); fixture.clean() }
        dot.start(assistant: fixture.store)
        let a = UUID(), b = UUID()
        dot.setViewing(a, active: true)
        dot.setViewing(b, active: true)
        dot.setViewing(a, active: false)
        #expect(dot.send("visible"))
        try await fixture.wait { !dot.isRunning }
        #expect(dot.unread == 0)
        dot.setViewing(b, active: false)
        #expect(dot.send("background"))
        try await fixture.wait { !dot.isRunning }
        #expect(dot.unread == 1)
        dot.stop()
        dot.start(assistant: fixture.store)
        #expect(dot.unread == 1 && dot.messages.count == 4)
        dot.setViewing(b, active: true)
        #expect(dot.unread == 0)
    }

    @Test func followUpsReviewOnlyTheLastLiveDirectQuestion() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault, runner: { _, _, _ in .init(text: "Never use model text as search terms") })
        defer { dot.stop(); f.clean() }
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        let draft = DotDraft()
        dot.start(assistant: f.store)
        #expect(dot.send("Swift testing tips"))
        try await f.wait { !dot.isRunning }
        #expect(draft.actions.handle("can you search for it?", dot: dot, cloud: cloud, assistant: f.store,
                                     draft: draft, searchProvider: .google))
        #expect(dot.messages.count == 2)
        #expect(!draft.browser.isPresented)
        #expect(draft.actions.searchReview?.terms == "Swift testing tips")
        #expect(draft.actions.searchReview?.url == SearchProvider.google.url(for: "Swift testing tips"))
        draft.actions.searchReview?.terms = "router.local"
        draft.actions.confirmSearch(dot: dot, cloud: cloud, draft: draft)
        #expect(draft.actions.active && dot.messages.count == 2)
        draft.actions.searchReview?.terms = "swift C++"
        #expect(draft.actions.searchReview?.url == SearchProvider.google.url(for: "swift C++"))
        draft.actions.cancel(dot: dot)
        #expect(!draft.actions.active && !draft.browser.isPresented)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(draft.actions.handle("look that up", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(draft.actions.searchReview?.terms == "")
        #expect(draft.actions.searchReview?.url == nil)
        #expect(dot.messages.count == 2)
        draft.actions.reset()
        #expect(dot.send("hello@example.org"))
        try await f.wait { !dot.isRunning }
        #expect(dot.suggestedSearch == nil)
    }

    @Test func layoutProbesDontResizeLiveDraft() throws {
        let view = SpellingEditorScrollView()
        view.setFrameSize(.init(width: 336, height: 40))
        view.editor.string = String(repeating: "Search for it. ", count: 100)
        view.configureWrapping()
        let container = try #require(view.editor.textContainer)
        let size = container.containerSize
        let selection = view.editor.selectedRange()
        for _ in 0..<12 {
            #expect(view.height(for: 1) > 0)
            #expect(view.height(for: 980) > 0)
            #expect(container.containerSize == size)
        }
        #expect(view.editor.selectedRange() == selection)
    }

    @Test func searchFromChatAndFollowUpsRemainUsable() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        defer { dot.stop(); f.clean() }
        dot.start(assistant: f.store)
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        let draft = DotDraft()
        // Simulate a long existing conversation on an isolated profile.
        let answer = String(repeating: "Notes on **Atlas**.\n", count: 52)
        for i in 0..<80 { dot.receipt("question \(i)", answer) }
        let start = ContinuousClock.now
        for _ in 0..<5 {
            #expect(draft.actions.handle("search for swift", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
            #expect(!draft.actions.busy && !dot.isRunning)
            await Task.yield()
        }
        print("Dot offline search dispatch, 5 requests at full turn count: \(ContinuousClock.now - start)")
        #expect(dot.messages.count == 160)
        #expect(dot.messages.last?.content.contains("Dot Cloud") == true)
        #expect(dot.send("search for it", options: .init(tool: .web, keywords: "swift language")))
        try await f.wait { !dot.isRunning }
        #expect(dot.error == nil)
        #expect(dot.send("Thanks"))
        try await f.wait { !dot.isRunning }
        #expect(dot.error == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func hostedChatWithDraftEditsAndSearch() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault, runner: { request, _, update in
            for i in 1...40 {
                try await Task.sleep(for: .milliseconds(4))
                update(.snapshot(String(repeating: "Working on the response. ", count: i)))
            }
            return .init(text: "**Ready**\n\n- First result\n- Second result")
        })
        let browser = BrowserStore(restoreSession: false, library: .init(directory: f.temp, vault: f.vault))
        defer { browser.closeWindow(); dot.stop(); f.clean() }
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        let draft = browser.dotDraft
        dot.start(assistant: f.store)
        try await f.connect()
        #expect(dot.configure(name: "Dot", face: .cloud, hue: 0.57))
        let target = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 690),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        func render<V: View>(_ content: V, _ name: String) async throws {
            let view = NSHostingView(rootView: content.environment(\.colorScheme, .dark))
            let size = view.fittingSize
            window.setContentSize(size)
            window.contentView = view
            try await Task.sleep(for: .milliseconds(140))
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: target.appendingPathComponent(name + ".png"))
        }
        try await render(DotPreferences(dot: dot, cloud: cloud, assistant: f.store, draft: draft, memoryOnly: false,
                                        openTools: {}).dotAppearance(dot), "dot-customize")
        #expect(dot.remember("I like answers with examples."))
        #expect(dot.send("My favourite colour is blue"))
        try await f.wait { !dot.isRunning }
        try await render(DotPreferences(dot: dot, cloud: cloud, assistant: f.store, draft: draft, memoryOnly: true,
                                        openTools: {}).dotAppearance(dot), "dot-memory")
        try await render(DotMemoryNotice(dot: dot, assistant: f.store).frame(width: 310).padding().background(DotStyle.canvas), "dot-saved")
        dot.forgetAllMemories()
        dot.clearChat()
        try await render(NewTabView(store: browser).tools.background(DotStyle.card), "dot-plus")
        let page = DotPage(dot: dot, cloud: cloud, store: browser, assistant: f.store, notebook: .init(vault: f.vault))
        window.setContentSize(NSSize(width: 1040, height: 690))
        let host = NSHostingView(rootView: page)
        host.sizingOptions = []
        window.contentView = host
        try await Task.sleep(for: .milliseconds(140))
        for _ in 0..<3 {
            #expect(dot.send("A short formatted answer"))
            for i in 1...12 {
                draft.text = String("search for it".prefix(i))
                window.setContentSize(NSSize(width: i.isMultiple(of: 2) ? 900 : 1040, height: 690))
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(6))
            }
            try await f.wait { !dot.isRunning }
            #expect(dot.error == nil)
            draft.text = "search for it"
            #expect(draft.actions.handle(draft.text, dot: dot, cloud: cloud, assistant: f.store, draft: draft))
            draft.text = ""
            host.layoutSubtreeIfNeeded()
            #expect(draft.actions.searchReview?.terms == "A short formatted answer")
            draft.actions.confirmSearch(dot: dot, cloud: cloud, draft: draft)
            #expect(!draft.actions.active)
        }
        #expect(dot.archivedMessages.count == 12)
    }
}
