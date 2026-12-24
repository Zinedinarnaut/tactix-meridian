import SwiftUI
import QuartzCore
import Testing
@testable import Atlas

@MainActor @Suite("Dot split browser", .serialized)
struct DotBrowserTabsTests {
    @Test func hidingPreservesTabsWhileClosingDestroysThem() throws {
        let tabs = DotBrowserTabs()
        #expect(!tabs.isPresented)
        #expect(tabs.open())
        let first = try #require(tabs.selected)
        let revision = first.revision
        tabs.expanded = true
        tabs.hide()
        #expect(!tabs.isPresented && !tabs.expanded)
        #expect(first.revision > revision)
        #expect(tabs.open())
        #expect(tabs.items.count == 1 && tabs.selected === first)
        #expect(tabs.add())
        let second = try #require(tabs.selected)
        #expect(first !== second && tabs.items.count == 2)
        tabs.select(first)
        #expect(tabs.selected === first)
        tabs.close(first)
        #expect(tabs.selected === second)
        tabs.select(first)
        #expect(tabs.selected === second)
        tabs.close(second)
        #expect(tabs.items.isEmpty && tabs.selected == nil && !tabs.isPresented)
    }

    @Test func explicitTakeoverSurvivesTabChangesAndRejectsChatRequests() throws {
        let tabs = DotBrowserTabs()
        tabs.bind(DotPiFixture().access)
        let address = try #require(URL(string: "https://example.org"))
        #expect(tabs.hasControl)
        #expect(tabs.open())
        let first = try #require(tabs.selected)
        tabs.takeOver()
        #expect(!tabs.hasControl)
        #expect(!tabs.openForDot(address))
        #expect(first.requestedURL == nil && first.frame == nil)
        tabs.add()
        tabs.hide()
        #expect(!tabs.openForDot(address))
        #expect(!tabs.isPresented)
        tabs.open()
        tabs.giveBack()
        #expect(tabs.hasControl)
        #expect(tabs.items.allSatisfy { $0.requestedURL == nil && $0.frame == nil })
        tabs.closeAll()
        #expect(tabs.hasControl && !tabs.isPresented)
    }

    @Test func invalidURLsAndExtraTabsDoNotReplaceExistingPages() throws {
        let tabs = DotBrowserTabs()
        let address = try #require(URL(string: "https://localhost/"))
        #expect(!tabs.openForDot(address))
        #expect(!tabs.open(address))
        #expect(tabs.items.isEmpty && !tabs.isPresented)
        for _ in 0..<DotBrowserTabs.limit { #expect(tabs.add()) }
        let selected = try #require(tabs.selected)
        #expect(!tabs.add() && !tabs.canAdd)
        #expect(tabs.selected === selected)
        tabs.reset()
        #expect(tabs.canAdd)
    }

    @Test func handshakePrecedesNavigationAndClosingSendsBoundSession() async throws {
        let pi = DotPiFixture()
        let tabs = DotBrowserTabs()
        #expect(!tabs.openForDot(pi.url))
        tabs.bind(pi.access)
        #expect(tabs.openForDot(pi.url))
        let session = try #require(tabs.selected)
        try await wait { pi.connections.first?.socket.input.count == 2 }
        let socket = try #require(pi.connections.first?.socket)
        #expect(socket.input == [.giveBack, .navigate(pi.url)])
        #expect(pi.connections.first?.id == session.identifier)
        session.input(.text("not in manual control"))
        tabs.takeOver()
        #expect(!tabs.openForDot(pi.url))
        session.input(.pointer(x: 4, y: 1, phase: .down, button: 0))
        session.input(.pointer(x: 5, y: 5, phase: .move, button: 0))
        session.input(.pointer(x: 6, y: 6, phase: .move, button: 0))
        session.input(.pointer(x: 8, y: 4, phase: .up, button: 0))
        session.input(.scroll(x: 0, y: 0, dy: 700))
        session.input(.scroll(x: 0, y: 0, dy: 900))
        try await wait { socket.input.count == 7 }
        #expect(Array(socket.input.suffix(5)) == [.takeOver, .pointer(x: 4, y: 1, phase: .down, button: 0),
            .pointer(x: 6, y: 6, phase: .move, button: 0), .pointer(x: 8, y: 4, phase: .up, button: 0),
            .scroll(x: 0, y: 0, dy: 1500)])
        tabs.giveBack()
        try await wait { socket.input.last == .giveBack }
        #expect(tabs.openForDot(pi.url))
        #expect(tabs.items.count == 1)
        tabs.close(session)
        try await wait { socket.input.last == .close && socket.closed }
        #expect(pi.closed.isEmpty)
    }

    @Test func switchAndReconnectRespectTakeoverWithoutReplayingKeystrokes() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access, lifetime: .seconds(40), retryDelay: .milliseconds(2))
        tab.show(assistantControl: true)
        #expect(tab.open(pi.url))
        tab.setControl(false)
        try await wait { tab.acceptsInput && pi.connections.first?.socket.input == [.takeOver] }
        let old = try #require(pi.connections.first?.socket)
        tab.input(.key("l", modifiers: 8))
        tab.input(.text("first"))
        try await wait { old.input.last == .text("first") }
        try await wait { old.reader != nil }
        old.drop()
        try await wait { pi.connections.count == 2 && pi.connections.last?.socket.input == [.takeOver] }
        #expect(pi.connections.allSatisfy { $0.id == tab.identifier })
        tab.hide()
        #expect(tab.frame == nil && !tab.open(pi.url))
        tab.reset()
        try await wait { pi.closed == [tab.identifier] }
    }

    @Test func repeatedSearchUsesOneDesktopDuringAndAfterHandshake() async throws {
        let pi = DotPiFixture()
        let tabs = DotBrowserTabs()
        defer { tabs.closeAll() }
        tabs.bind(pi.access)
        let terms = try #require(DotBrowserPolicy.destination("search for it", provider: .duckDuckGo))
        #expect(tabs.openForDot(pi.url))
        #expect(tabs.openForDot(terms))
        try await wait { pi.connections.first?.socket.input.last == .navigate(terms) }
        let socket = try #require(pi.connections.first?.socket)
        #expect(socket.input == [.giveBack, .navigate(terms)])
        #expect(tabs.openForDot(pi.url))
        try await wait { socket.input.last == .navigate(pi.url) }
        #expect(tabs.items.count == 1 && pi.connections.count == 1)
    }

    @Test func stalledPingReconnectsButQuietPixelsDoNot() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access, retryDelay: .milliseconds(2),
                                    heartbeatInterval: .milliseconds(30), heartbeatTimeout: .milliseconds(65))
        defer { tab.reset() }
        tab.show(assistantControl: false)
        try await wait { pi.connections.first?.socket.pings ?? 0 >= 2 }
        let first = try #require(pi.connections.first?.socket)
        #expect(tab.live && pi.connections.count == 1)
        first.pingDelay = .seconds(5)
        tab.input(.text("once"))
        try await wait { first.closed && pi.connections.count == 2 && pi.connections.last?.socket.input == [.takeOver] }
        #expect(first.input.last == .text("once"))
        #expect(tab.acceptsInput)
    }

    @Test func quickReturnRetriesBrieflyWhileOldAttachmentExits() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access)
        defer { tab.reset() }
        tab.show(assistantControl: false)
        try await wait { tab.live }
        tab.hide()
        #expect(!tab.live && tab.frame == nil)
        pi.busyOnce = true
        tab.show(assistantControl: false)
        try await wait { tab.live && pi.connections.count == 2 && pi.connections.last?.socket.input == [.takeOver] }
        #expect(tab.message == nil && tab.acceptsInput)
    }

    @Test func slowConsumerKeepsNewestDesktopAndRejectsWrongSession() async throws {
        let socket = DotPiFixture.Socket()
        defer { socket.cancel() }
        let id = UUID()
        let stream = socket.frames(session: id)
        let image = try DotPiFixture.image()
        for index in 1...5 {
            try await wait { socket.reader != nil }
            let reader = try #require(socket.reader)
            socket.reader = nil
            reader.resume(returning: DotBrowserFrame(session: id, image: image, title: String(index)))
        }
        // The producer has reached receive() again, so all five frames have
        // been produced before SwiftUI attempts to render a single one.
        try await wait { socket.reader != nil }
        var iterator = stream.makeAsyncIterator()
        let recent = try await iterator.next()
        #expect(recent?.title == "5")
        socket.reader?.resume(returning: DotBrowserFrame(session: UUID(), image: image, title: "Other tab"))
        socket.reader = nil
        do {
            _ = try await iterator.next()
            Issue.record("Unexpected frame crossed browser sessions")
        } catch {
            #expect(error as? CTOSAccountError == .invalidResponse)
        }
    }

    @Test func decodedFramesFollowOnlyTheCurrentLayerAndClearOnHide() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access)
        defer { tab.reset() }
        let first = CALayer()
        tab.attachDisplay(first)
        #expect(first.contents == nil)
        tab.show(assistantControl: false)
        try await wait { first.contents != nil && pi.connections.first?.socket.reader != nil }
        let second = CALayer()
        tab.attachDisplay(second)
        tab.detachDisplay(first) // SwiftUI can dismantle the old view after the new one appears.
        #expect(first.contents == nil && second.contents != nil)
        let socket = try #require(pi.connections.first?.socket)
        let image = try DotPiFixture.image()
        let reader = try #require(socket.reader)
        socket.reader = nil
        reader.resume(returning: .init(session: tab.identifier, image: image, title: nil))
        try await wait { (second.contents as AnyObject?) === image }
        #expect(first.contents == nil && tab.frame === image)
        tab.hide()
        #expect(second.contents == nil && tab.frame == nil)
    }

    @Test func motionAndDiscreteInputsLeaveRoomForSixtyFrameAcknowledgements() throws {
        var pace = DotBrowserInputPace()
        let start = ContinuousClock.now
        #expect(pace.reserve(at: start, urgent: false) == nil)
        let retryAt = pace.reserve(at: start, urgent: false)
        let deadline = try #require(retryAt)
        #expect(start.duration(to: deadline) < .milliseconds(10))
        #expect(pace.reserve(at: start, urgent: true) == nil) // Final button up can flush immediately.
        var now = start
        var sent = 2
        for index in 0..<256 {
            let urgent = index.isMultiple(of: 3)
            if let retry = pace.reserve(at: now, urgent: urgent) {
                now = retry
                if now >= start.advanced(by: .seconds(1)) { break }
                #expect(pace.reserve(at: now, urgent: urgent) == nil)
            }
            sent += 1
        }
        #expect((119...125).contains(sent))
        #expect(sent + 60 < 256)
    }

    @Test func mixedMotionRespectsKeyboardAndControlBoundaries() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access)
        defer { tab.reset() }
        tab.show(assistantControl: false)
        try await wait { pi.connections.first?.socket.input == [.takeOver] }
        let socket = try #require(pi.connections.first?.socket)
        let sequence: [DotBrowserCommand] = [
            .pointer(x: 3, y: 8, phase: .move, button: 0), .scroll(x: 3, y: 8, dy: 96),
            .pointer(x: 5, y: 9, phase: .move, button: 0), .scroll(x: 5, y: 9, dy: -96),
            .key("l", modifiers: 8)
        ]
        for event in sequence { tab.input(event) }
        try await wait { socket.input.last == sequence.last }
        #expect(socket.input == [.takeOver] + sequence)
        tab.input(.scroll(x: 8, y: 8, dy: -96))
        tab.setControl(true)
        try await wait { socket.input.last == .giveBack }
        #expect(socket.input == [.takeOver] + sequence + [.giveBack])
    }

    @Test func pointerBurstPreservesFinalPositionBeforeKeyboardInput() async throws {
        let pi = DotPiFixture()
        let tab = DotBrowserSession(access: pi.access)
        defer { tab.reset() }
        tab.show(assistantControl: false)
        try await wait { pi.connections.first?.socket.input == [.takeOver] }
        let socket = try #require(pi.connections.first?.socket)
        for index in 0..<768 {
            tab.input(.pointer(x: 234, y: index, phase: .move, button: 0))
        }
        tab.input(.key("t", modifiers: 8))
        try await wait { socket.input.last == .key("t", modifiers: 8) }
        #expect(socket.input == [.takeOver, .pointer(x: 234, y: 767, phase: .move, button: 0),
                                .key("t", modifiers: 8)])
    }

    @Test func activeFirstResponderRoutesTypingOnlyToTheSelectedDesktop() async throws {
        let pi = DotPiFixture()
        let tabs = DotBrowserTabs()
        tabs.bind(pi.access)
        #expect(tabs.open())
        let session = try #require(tabs.selected)
        try await wait { session.acceptsInput }
        let socket = try #require(pi.connections.first?.socket)
        let view = DotBrowserInput(frame: NSRect(x: 0, y: 0, width: 512, height: 384))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close(); tabs.closeAll() }
        view.session = session
        view.revision = session.revision
        view.tabs = tabs
        #expect(window.makeFirstResponder(view))
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
        #expect(view.performKeyEquivalent(with: event))
        #expect(!tabs.hasControl)
        view.insertText("A test", replacementRange: .init(location: NSNotFound, length: 0))
        try await wait { socket.input.last == .text("A test") }
        #expect(Array(socket.input.suffix(3)) == [.takeOver, .key("l", modifiers: 8), .text("A test")])
        tabs.giveBack()
        view.yieldFocus()
        view.insertText("not focused", replacementRange: .init(location: NSNotFound, length: 0))
        #expect(tabs.hasControl)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 256, y: 192),
             modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
             eventNumber: 1, clickCount: 1, pressure: 1))
        view.mouseDown(with: click)
        #expect(!tabs.hasControl)
        try await wait { socket.input.last == .pointer(x: 512, y: 384, phase: .down, button: 0) }
        #expect(!socket.input.contains(.text("not focused")))
        tabs.add()
        #expect(!view.acceptsFirstResponder && !tabs.hasControl)
    }

    @Test func expirationAndSignOutDropFramesAndQueuedText() async throws {
        let pi = DotPiFixture()
        let session = DotBrowserSession(access: pi.access, lifetime: .milliseconds(150))
        session.show(assistantControl: false)
        try await wait { session.acceptsInput }
        try await wait { session.expired }
        #expect(session.frame == nil)
        session.reconnect()
        try await wait { session.acceptsInput }
        session.input(.text("Stale account"))
        pi.valid = false
        #expect(session.frame == nil && !session.open(pi.url))
        session.reset()
        #expect(pi.connections.allSatisfy { !$0.socket.input.contains(.text("Stale account")) })
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderSplitBrowser() async throws {
        let target = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let browser = BrowserStore(restoreSession: false, library: LibraryStore(directory: fixture.temp, vault: fixture.vault))
        let dot = DotStore(vault: fixture.vault, runner: { _, _, _ in
            .init(text: "The team published **two small updates**. [Release notes](https://example.org/) cover faster indexing and quick access to the reader.")
        })
        dot.start(assistant: fixture.store)
        defer { browser.closeWindow(); dot.stop() }
        for _ in 0..<2 {
            #expect(dot.send("What changed this week?"))
            try await fixture.wait { !dot.isRunning }
        }
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: fixture.vault, apiFactory: { _ in CloudAccountAPI() })
        let cloud = DotCloudStore(account: account, vault: fixture.vault) { _, _, _ in DotCloudState() }
        defer { cloud.stop() }
        await account.signIn(username: "fixture", password: "test")
        cloud.start()
        cloud.setEnabled(true)
        let tabs = browser.dotDraft.browser
        let pi = DotPiFixture()
        pi.owner = try #require(cloud.browserOwner)
        pi.delay = .milliseconds(410)
        tabs.bind(pi.access)
        tabs.open()
        let page = DotPage(dot: dot, cloud: cloud, store: browser, assistant: fixture.store, notebook: .init(vault: fixture.vault))
        let view = NSHostingView(rootView: page)
        view.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1230, height: 866),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for (label,width,height,delay) in [("wake",1230,866,120), ("normal",1230,866,700),
                                          ("expanded",1230,866,360), ("narrow",740,465,360),
                                          ("compact",690,475,360), ("pi",1230,866,900)] {
            if label == "expanded" { tabs.expanded = true }
            if label == "narrow" { tabs.takeOver() }
            if label == "pi" {
                #expect(!tabs.openForDot(pi.url))
                tabs.expanded = true
                tabs.takeOver()
            }
            window.setContentSize(NSSize(width: width, height: height))
            try await Task.sleep(for: .milliseconds(delay))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: target).appendingPathComponent("dot-browser-\(label).png"))
        }
    }
}
