import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot automatic requests and Canvas", .serialized)
struct DotIntelligenceTests {
    @Test func pageConnectionFollowsActiveSiteAndNeverBypassesPrivacy() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = LibraryStore(directory: f.temp, vault: f.vault)
        let browser = BrowserStore(restoreSession: false, library: library, resourceDefaults: f.defaults)
        let incognito = BrowserStore(isPrivate: true, library: library, resourceDefaults: f.defaults)
        defer { browser.closeWindow(); incognito.closeWindow() }
        #expect(!DotPageConnection.allowed(browser, assistant: f.store))
        browser.selectedTab.url = "https://example.org/"
        incognito.selectedTab.url = "https://example.org/"
        #expect(!DotPageConnection.allowed(incognito, assistant: f.store))
        #expect(DotPageConnection.allowed(browser, assistant: f.store))
        try await f.connect()
        #expect(DotPageConnection.allowed(browser, assistant: f.store))
        browser.selectedTab.isLoading = true
        #expect(!DotPageConnection.allowed(browser, assistant: f.store))
        browser.selectedTab.isLoading = false
        SiteVisibility(store: browser, assistant: f.store).setAllowed(false)
        #expect(!DotPageConnection.allowed(browser, assistant: f.store))
        browser.selectedTab.url = "https://sub.example.org/"
        #expect(!DotPageConnection.allowed(browser, assistant: f.store))
        browser.selectedTab.url = "https://example.net/"
        #expect(DotPageConnection.allowed(browser, assistant: f.store))
        #expect(f.groq.requests.isEmpty && f.apple.requests.isEmpty)
    }

    @Test func modeChangesWithTheRequest() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop() }
        dot.setResponseMode(.deep)
        #expect(dot.send("hello!"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.fastConversation == true)
        dot.setResponseMode(.fast)
        #expect(dot.send("Compare and debug two algorithms"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.effort == .high)
        #expect(f.groq.requests.last?.fastConversation == false)
        #expect(DotIntelligence.mode(for: "How do bees communicate?") == .adaptive)
        await f.store.send(prompt: "hello!", automaticEffort: true)
        #expect(f.groq.requests.last?.fastConversation == true)
        await f.store.send(prompt: "Review this code", automaticEffort: true)
        #expect(f.groq.requests.last?.effort == .high)
    }

    @Test func plansAreBoundToEnabledToolsAndReviewedTerms() throws {
        let mcp = DotToolSelection(serverID: UUID(), tool: DotMCPTool(name: "find_events", description: "PRIVATE_DESCRIPTION", inputSchema: "PRIVATE_SCHEMA"))
        let skill = try #require(DotPlugin.connected.skills.first { $0.name == "notebook" })
        let catalog = DotToolCatalog(prompt: "Research Swift on GitHub", cloud: true, skills: [skill], tools: [mcp])
        #expect(catalog.decode(#"{"tool":"github","keywords":"swiftlang/swift"}"#) == .research(.init(tool: .github, keywords: "swiftlang/swift")))
        #expect(catalog.decode(#"{"tool":"wikipedia","keywords":"Swift","swarm":true}"#) == .research(.init(tool: .wikipedia, keywords: "Swift", swarm: true)))
        #expect(catalog.decode(#"{"tool":"s_notebook"}"#) == .skill(skill))
        #expect(catalog.decode(#"{"tool":"m0"}"#) == .mcp(mcp))
        #expect(!catalog.instructions.contains("PRIVATE_"))
        #expect(!catalog.instructions.contains(mcp.serverID.uuidString))
        for raw in [#"{"tool":"web","keywords":"a@b.com"}"#, #"{"tool":"web","keywords":""}"#,
                    #"{"tool":"m9"}"#, #"{"tool":"s_browse"}"#, #"{"tool":"d1"}"#,
                    #"{"tool":"whiteboard"}"#, #"{"tool":"shell"}"#] {
            #expect(catalog.decode(raw) == nil)
        }
        #expect(!DotIntelligence.candidate("search using my password: hidden"))
        #expect(!DotIntelligence.candidate("Do not search the web"))
        #expect(!DotIntelligence.candidate("search my whiteboard"))
        #expect(DotIntelligence.candidate("What is the latest Swift release?"))
        #expect(DotIntelligence.expression("What is (12 + 4) * 6?") == "(12 + 4) * 6")
        #expect(DotIntelligence.expression("2 + delete things") == nil)
        #expect(DotIntelligence.blank("Open a blank canvas"))
        #expect(DotIntelligence.deskTools.allSatisfy { ![.mindMap, .whiteboard, .corkboard, .brainstorm].contains($0) })
        let local = DotToolCatalog(prompt: "Open my downloads", cloud: false, skills: [], tools: [])
        #expect(local.fallback() == .desk(.downloads))
        #expect(local.decode(#"{"tool":"swarm"}"#) == nil)
    }

    @Test func opensOnlyForNewCompleteAnswers() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let fence = String(repeating: "\u{60}", count: 3)
        let snippet = "import SwiftUI\nstruct Model {}"
        let output = "Here's the result.\n\(fence)swift\n\(snippet)\n\(fence)"
        let dot = DotStore(vault: f.vault, runner: { _, _, _ in .init(text: output) })
        dot.start(assistant: f.store)
        defer { dot.stop() }
        let view = CanvasPresentation()
        #expect(dot.send("Write a model", canvas: view))
        try await f.wait { !dot.isRunning }
        let id = try #require(view.selected)
        let doc = try #require(dot.canvases.documents[id])
        #expect(doc.language == "swift")
        #expect(doc.text.trimmingCharacters(in: .whitespacesAndNewlines) == snippet)
        view.close()
        dot.stop()
        dot.start(assistant: f.store)
        #expect(!view.visible)
        #expect(CanvasTrigger.document(answer: "Hi!", prompt: "Hello") == nil)
        #expect(CanvasTrigger.document(answer: "Hi!", prompt: "Use canvas") != nil)
        #expect(CanvasTrigger.document(answer: output, prompt: "No canvas please") == nil)
        #expect(CanvasTrigger.document(answer: "api_key: hidden", prompt: "use canvas") == nil)
        #expect(CanvasTrigger.document(answer: String(repeating: "paragraph ", count: 150), prompt: "write") != nil)
        let mixed = try #require(CanvasTrigger.document(answer: output + "\n" + output, prompt: "write"))
        #expect(mixed.text.contains("Here's the result.") && mixed.language == nil)
    }

    @Test func encryptedVersionsSurviveQuitAndStayInProfile() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        var doc = CanvasDocument(title: "Private title", text: "Unpublished draft")
        #expect(dot.canvases.create(doc, persist: true))
        doc.type("Subsequent changes")
        dot.canvases.update(doc)
        #expect(dot.prepareForQuit())
        let second = CanvasLibrary(vault: f.vault)
        #expect(second.open(doc.id))
        #expect(second.documents[doc.id]?.text == "Subsequent changes")
        #expect(second.documents[doc.id]?.canGoBack == true)
        let file = try f.vault.recordURL(for: "dot-canvas-" + doc.id.uuidString)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data(doc.text.utf8)) == nil)
        let other = CanvasLibrary(vault: f.vault.scopedProfile(UUID()))
        #expect(!other.open(doc.id))
        second.remove(doc.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!CanvasLibrary(vault: f.vault).open(doc.id))
    }

    @Test func temporaryOnlyPersistsWhenSaved() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = CanvasLibrary(vault: f.vault)
        let view = CanvasPresentation()
        #expect(view.handle("Put that in canvas", library: library, persist: false, previous: "Private text"))
        let id = try #require(view.selected)
        view.close()
        #expect(library.flush() && library.temporary.contains(id))
        #expect(!CanvasLibrary(vault: f.vault).open(id))
        library.keep(id)
        #expect(!library.temporary.contains(id))
        #expect(CanvasLibrary(vault: f.vault).open(id))
    }

    @Test func chatListsAndReopensStoredCanvasesWithoutRecreatingThem() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = CanvasLibrary(vault: f.vault)
        let view = CanvasPresentation()
        var doc = CanvasDocument(title: "Trip brief", text: "Original")
        doc.type("Draft")
        view.show(doc, in: library)
        view.close()
        let restored = CanvasLibrary(vault: f.vault)
        func ask(_ prompt: String) -> Bool {
            view.handle(prompt, library: restored, persist: true, previous: nil)
        }
        #expect(!ask("Write a speech in canvas"))
        #expect(ask("Show me my saved canvases"))
        #expect(view.browsing && restored.documents.isEmpty)
        #expect(ask("Can you open my canvas called “Trip brief”?"))
        #expect(view.selected == doc.id && restored.documents[doc.id] == doc)
        view.close()
        #expect(ask("Reopen my last canvas"))
        #expect(view.selected == doc.id)
        #expect(ask("Open a blank canvas"))
        let blank = try #require(view.selected)
        #expect(blank != doc.id)
        #expect(ask("List my canvases"))
        let first = try #require(restored.entries.first?.id)
        #expect(ask("Open canvas #1"))
        #expect(view.selected == first && !view.browsing)
        #expect(ask("Open canvas 999"))
        #expect(view.browsing && view.listNotice != nil)
        #expect(restored.items.count == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderIntegratedEditor() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let state = CanvasPresentation()
        let sample = CanvasDocument(title: "Morning briefing", text: "import Foundation\n\nfunc welcome(_ name: String) -> String {\n    // A short greeting\n    return \"Hello, \\(name)!\"\n}\n", language: "swift")
        state.show(sample, in: dot.canvases)
        let host = NSHostingView(rootView: CanvasHost(dot: dot, assistant: f.store, presentation: state, available: 720))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 576, height: 660), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("canvas-integrated.png"))
    }
}
