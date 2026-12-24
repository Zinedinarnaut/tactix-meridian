#if ATLAS_ISOLATION_TEST
import AppKit
import SwiftUI
import ChromiumBridge
import Darwin

// Compiled only into a disposable GUI fixture. This exercises the shipping
// SwiftUI views, stores and application delegate and never opens a daily vault.
@MainActor enum IsolationFixture {
    static var started = false
    static func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    static func wait(_ description: String, seconds: Double = 10, _ check: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !check(), Date() < end { try? await Task.sleep(for: .milliseconds(60)) }
        guard check() else { log("FAIL " + description); exit(1) }
        log("PASS " + description)
    }

    static func closeTitle() -> String? {
        guard let menu = NSApp.mainMenu else { return nil }
        let file = menu.items.compactMap(\.submenu).first { $0.items.contains { $0.title == "New Tab" } }
        // SwiftUI lazily supplies a new set of items when File opens. Ask
        // for the same delegate update before checking the validated items.
        if let file {
            file.delegate?.menuNeedsUpdate?(file)
            file.update()
        }
        let commands: [NSMenuItem] = menu.items.flatMap { $0.submenu?.items ?? [] }
        let matches = commands.filter { $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == .command }
        return matches.count == 1 && matches.first?.isEnabled == true ? matches.first?.title : nil
    }

    static func checkCloseTab(_ store: BrowserStore) async {
        // Ask for activation once, only for this disposable window. Do not
        // steal focus back in a loop if the user switches applications.
        if !NSApp.isActive || store.browserWindow?.isKeyWindow != true {
            NSApp.activate()
            store.browserWindow?.makeKeyAndOrderFront(nil)
        }
        await wait("browser scene has focus for shortcut verification", seconds: 18) {
            NSApp.isActive && store.browserWindow?.isKeyWindow == true
        }
        await wait("Command-W belongs exclusively to Close Tab") {
            let targets = BrowserCommandTarget.shared
            return NSApp.isActive && store.browserWindow?.isKeyWindow == true &&
                targets.browser(in: NSApp.keyWindow) === store && targets.browserIsKey && closeTitle() == "Close Tab"
        }
        // Exercise this fixture's actual menu, without posting any system keys.
        guard let window = store.browserWindow else { log("FAIL missing window"); exit(1) }
        func performCommand(_ character: String, code: UInt16, in receiver: NSWindow) {
            guard receiver.isKeyWindow, NSApp.isActive, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: receiver.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
            ), NSApp.mainMenu?.performKeyEquivalent(with: event) == true else {
                log("FAIL Command-\(character) dispatch in the fixture menu"); exit(1)
            }
        }
        let initial = store.tabs.map(\.id)
        let prior = store.selection
        performCommand("t", code: 17, in: window)
        await wait("Command-T selects the new tab") {
            store.tabs.count == initial.count + 1 && !initial.contains(store.selection) && store.selectedTab.isHome
        }
        performCommand("w", code: 13, in: window)
        await wait("Command-W closes just the selected tab") {
            store.tabs.map(\.id) == initial && store.selection == prior && window.isVisible
        }
        func visibleWindows() -> Set<ObjectIdentifier> {
            Set(NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.map { ObjectIdentifier($0) })
        }
        let originalWindows = visibleWindows()
        func browserOwnsCommands() -> Bool {
            let target = BrowserCommandTarget.shared
            return NSApp.isActive && window.isKeyWindow && window.attachedSheet == nil &&
                target.browser(in: NSApp.keyWindow) === store && target.browserIsKey &&
                visibleWindows() == originalWindows && closeTitle() == "Close Tab"
        }
        performCommand(",", code: 43, in: window)
        // Give SwiftUI time to mount the contents and present any unintended second window.
        try? await Task.sleep(for: .milliseconds(350))
        await wait("Command-comma opens a Settings tab in the original browser window") {
            browserOwnsCommands() && store.tabs.count == initial.count + 1 &&
                store.selectedTab.internalPage == .settings && store.selectedTab.webView == nil
        }
        let settings = store.selectedTab
        store.select(prior)
        performCommand(",", code: 43, in: window)
        await wait("Command-comma selects the existing Settings tab") {
            browserOwnsCommands() && store.selectedTab === settings && store.tabs.count == initial.count + 1
        }
        store.openSettings(.assistant)
        await wait("Assistant settings use the same tab and retain Close Tab") {
            browserOwnsCommands() && store.selectedTab === settings && store.settingsCategory == .assistant &&
                store.tabs.count == initial.count + 1
        }
        performCommand("w", code: 13, in: window)
        await wait("Command-W closes Settings and restores the original tabs, selection and commands") {
            browserOwnsCommands() && window.isVisible && store.tabs.map(\.id) == initial && store.selection == prior
        }
    }

    static func checkProfileMenu(_ store: BrowserStore) async {
        guard let owner = store.browserWindow else { exit(1) }
        func anchors(_ view: NSView, named name: String) -> [NSView] {
            if view.identifier?.rawValue == name { return [view] }
            return view.subviews.flatMap { anchors($0, named: name) }
        }
        func click(_ view: NSView) {
            guard let window = view.window, window.isKeyWindow else { log("FAIL menu focus"); exit(1) }
            let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(1) }
                window.sendEvent(event)
            }
        }
        let ids = store.tabs.map(\.id)
        guard let root = owner.contentView, let button = anchors(root, named: "AtlasProfileAnchor").first else {
            log("FAIL profile button missing"); exit(1)
        }
        click(button)
        await wait("compact profile menu opens on the browser") {
            NSApp.keyWindow?.parent === owner && NSApp.keyWindow?.frame.width == 228
        }
        guard let menu = NSApp.keyWindow, let surface = menu.contentView else { exit(1) }
        // The panel can become key before the first SwiftUI layout pass.
        await wait("all six profile rows have clickable geometry") {
            surface.layoutSubtreeIfNeeded()
            let rows = anchors(surface, named: "AtlasProfileSubmenu")
            return rows.count == 6 && rows.allSatisfy {
                $0.window === menu && !$0.bounds.isEmpty && surface.bounds.contains($0.convert($0.bounds, to: surface))
            }
        }
        let rows = anchors(surface, named: "AtlasProfileSubmenu")
        guard rows.count == 6 else { log("FAIL profile menu entries"); exit(1) }
        for row in rows {
            click(row)
            await wait("profile submenu opens beside the main panel") {
                guard let detail = NSApp.keyWindow, detail.parent === menu else { return false }
                return detail.frame.width == 258 && detail.frame.height > 32 && !detail.frame.intersects(menu.frame)
            }
            NSApp.keyWindow?.cancelOperation(nil)
            await wait("submenu dismissal returns to profile menu") { menu.isKeyWindow }
        }
        menu.cancelOperation(nil)
        await wait("profile dismissal restores browser commands and preserves tabs") {
            owner.isKeyWindow && !menu.isVisible && BrowserCommandTarget.shared.browserIsKey && store.tabs.map(\.id) == ids
        }
    }

    static func checkIsland(_ store: BrowserStore) async {
        guard let window = store.browserWindow, let root = window.contentView else { exit(1) }
        func anchor(_ view: NSView) -> IslandAnchorView? {
            if let view = view as? IslandAnchorView { return view }
            for child in view.subviews {
                if let result = anchor(child) { return result }
            }
            return nil
        }
        let original = store.selection
        await wait("Island attaches to the active browser without taking focus") {
            anchor(root)?.presentedFrame != nil && NSApp.keyWindow === window
        }
        guard let island = anchor(root), let frame = island.presentedFrame else { exit(1) }
        island.state.pointer(true)
        await wait("Island hover expands over the same window") {
            island.state.expanded && island.presentedFrame?.width == IslandGeometry.expandedWidth && window.isKeyWindow
        }
        for section in IslandSection.allCases {
            island.state.open(section)
            try? await Task.sleep(for: .milliseconds(130))
            guard island.state.section == section, window.isKeyWindow else { log("FAIL Island section switch"); exit(1) }
        }
        island.state.pointer(false)
        await wait("Island collapses and returns to its original bounds") {
            !island.state.expanded && island.presentedFrame == frame && original == store.selection
        }
        await wait("Workspace menu includes boards and the launcher") {
            guard let workspace = NSApp.mainMenu?.item(withTitle: "Workspace")?.submenu else { return false }
            workspace.delegate?.menuNeedsUpdate?(workspace)
            workspace.update()
            return workspace.item(withTitle: "Open Workspace")?.isEnabled == true &&
                workspace.item(withTitle: "Open Whiteboard")?.isEnabled == true
        }
        store.runDesk(.workspace)
        await wait("Workspace launcher opens in the current tab") {
            store.desk.popup == .workspace && store.selection == original
        }
        try? await Task.sleep(for: .milliseconds(300))
        store.desk.popup = nil
        await wait("Workspace dismissal keeps the original tab") { window.isKeyWindow && store.selection == original }
        store.runDesk(.answers)
        await wait("Saved answers opens from the same launcher") { window.attachedSheet != nil }
        await wait("Island stays hidden over sheets") { island.presentedFrame == nil }
        try? await Task.sleep(for: .milliseconds(400))
        if let sheet = window.attachedSheet, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            if !sheet.performKeyEquivalent(with: escape) { sheet.sendEvent(escape) }
        }
        await wait("Dismissing saved answers restores the island") { window.attachedSheet == nil && island.presentedFrame != nil }
    }

    static func checkWhiteboard(_ store: BrowserStore) async {
        let original = store.selection
        guard let window = store.browserWindow, let content = window.contentView else { exit(1) }
        func surface() -> BoardCanvas? {
            content.hitTest(CGPoint(x: content.bounds.midX, y: content.bounds.midY)) as? BoardCanvas
        }
        await wait("Open Whiteboard is enabled in the browser menu") {
            NSApp.mainMenu?.items.contains { $0.submenu?.item(withTitle: "Open Whiteboard")?.isEnabled == true } == true
        }
        guard let command = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11),
            NSApp.mainMenu?.performKeyEquivalent(with: command) == true else { log("FAIL whiteboard shortcut"); exit(1) }
        await wait("whiteboard tab receives pointer events") {
            store.selectedTab.isWhiteboard && surface()?.editor.library.current != nil
        }
        guard let canvas = surface() else { exit(1) }
        let editor = canvas.editor
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(editor.screen(point), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(1) }
            window.sendEvent(event)
        }
        send(.leftMouseDown, .init(x: -94, y: 0))
        send(.leftMouseDragged, .init(x: 94, y: 0))
        send(.leftMouseUp, .init(x: 94, y: 0))
        await wait("marker draws a stroke on the board") {
            editor.items.count == 1 && editor.items.first?.kind == .pen
        }
        editor.choose(.eraser)
        send(.leftMouseDown, .init(x: 0, y: -55))
        send(.leftMouseDragged, .init(x: 0, y: 55))
        send(.leftMouseUp, .init(x: 0, y: 55))
        await wait("dry eraser splits ink and the vault saves it") {
            editor.items.count == 2 && !editor.library.hasUnsavedChanges
        }
        store.closeTab(store.selection)
        await wait("return from whiteboard to original browser tab") { store.selection == original }
    }

    static func checkClipboard(_ store: BrowserStore) async {
        guard let profile = BrowserProfileResources.allCached.first(where: { $0.library === store.library }) else {
            log("FAIL missing fixture profile"); exit(1)
        }
        let board = NSPasteboard.withUniqueName()
        let name = "AtlasClipboardFixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        var reads = 0
        let clipboard = AtlasClipboardStore(vault: profile.vault, defaults: defaults, pasteboard: {
            reads += 1
            return board
        })
        defer {
            clipboard.setEnabled(false)
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        clipboard.start(library: store.library)
        board.clearContents()
        board.setString("Existing copy", forType: .string)
        guard !clipboard.enabled, reads == 0 else { log("FAIL clipboard before opt-in"); exit(1) }
        clipboard.setEnabled(true)
        await wait("clipboard establishes a baseline without saving old contents") { reads > 1 && clipboard.entries.isEmpty }
        board.clearContents()
        board.setString("Test copy", forType: .string)
        await wait("foreground pasteboard change reaches the fixture vault") { clipboard.entries.first?.text == "Test copy" }
        board.clearContents()
        board.setString("Concealed copy", forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let saved = reads
        await wait("concealed change is ignored") { reads > saved && clipboard.entries.count == 1 }
        clipboard.setEnabled(false)
        let paused = reads
        board.clearContents()
        board.setString("After pause", forType: .string)
        try? await Task.sleep(for: .milliseconds(550))
        guard reads == paused && clipboard.entries.count == 1 else { log("FAIL pasteboard pause"); exit(1) }
        clipboard.clear()
        log("PASS paused capture leaves the clipboard alone")
    }

    static func checkDesk(_ store: BrowserStore, view: NCChromiumView) async {
        guard let window = store.browserWindow, view.window === window else { exit(1) }
        view.focusPage()
        func menu() -> NSMenu? {
            guard let desk = NSApp.mainMenu?.item(withTitle: "Workspace")?.submenu else { return nil }
            desk.delegate?.menuNeedsUpdate?(desk)
            desk.update()
            return desk
        }
        await wait("Workspace menu actions are enabled with Chromium focused") {
            guard window.isKeyWindow, window.firstResponder === view, let desk = menu() else { return false }
            return ["Command Palette…", "Split Screen…", "Corkboard", "Notebook", "Mind Map",
                    "Clip Webpage…", "Focus Timer…", "Clipboard History", "Smart History"].allSatisfy {
                desk.item(withTitle: $0)?.isEnabled == true
            }
        }
        // Hover changes the selected command. Keep the disposable sheet
        // clear of a stationary pointer without moving the user's mouse.
        let originalFrame = window.frame
        if let screen = window.screen?.visibleFrame,
           abs(NSEvent.mouseLocation.x - originalFrame.midX) < 310 {
            let center = NSEvent.mouseLocation.x < screen.midX ? screen.maxX - 305 : screen.minX + 305
            window.setFrameOrigin(NSPoint(x: center - originalFrame.width / 2, y: originalFrame.minY))
        }
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40),
            NSApp.mainMenu?.performKeyEquivalent(with: event) == true else { log("FAIL Command-K dispatch"); exit(1) }
        await wait("Command-K opens the palette") { store.desk.sheet == .palette && window.attachedSheet != nil }
        await wait("palette search accepts keyboard input") {
            guard let sheet = window.attachedSheet else { return false }
            return sheet.isKeyWindow && sheet.firstResponder is NSTextView
        }
        func sheetKey(_ key: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
            guard let sheet = window.attachedSheet, sheet.isKeyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                      characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else {
                log("FAIL Desk keyboard focus"); exit(1)
            }
            if !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
        }
        let original = store.selection
        sheetKey("\u{F701}", code: 125, flags: [.numericPad,.function])
        try? await Task.sleep(for: .milliseconds(120))
        sheetKey("\r", code: 36)
        await wait("palette Down and Return select Corkboard") {
            window.attachedSheet == nil && store.selectedTab.internalPage == .corkboard
        }
        window.setFrame(originalFrame, display: true)
        store.closeTab(store.selection)
        await wait("palette returns to the same browser") {
            window.attachedSheet == nil && window.isKeyWindow && store.selectedTab.webView === view &&
                original == store.selection && view.window === window
        }
        view.focusPage()
        let page = await AtlasClipSource.excerpt(view)
        guard page.0 == "Page excerpt", page.1 == "Atlas sample content" else { log("FAIL clip page excerpt"); exit(1) }
        let selectionMade = await withCheckedContinuation { reply in
            view.evaluateJavaScript("(() => { const s=window.getSelection(); s.selectAllChildren(document.querySelector('p')); return s.toString() })()") { value, _ in
                reply.resume(returning: (value as? String) == "Atlas sample content")
            }
        }
        let selection = await AtlasClipSource.excerpt(view)
        guard selectionMade, selection.0 == "Selection", selection.1 == "Atlas sample content" else {
            log("FAIL clip selected text"); exit(1)
        }
        log("PASS clip reads fixture paragraph and explicit selection")
        guard let image = await AtlasClipSource.screenshot(view), let bitmap = NSBitmapImageRep(data: image),
              bitmap.pixelsWide > 100, bitmap.pixelsHigh > 100 else { log("FAIL clip viewport"); exit(1) }
        log("PASS clip captures a decodable Chromium viewport")
        guard let assistant = BrowserProfileResources.allCached.first(where: { $0.library === store.library })?.assistant,
              DotPageConnection.allowed(store, assistant: assistant),
              let visual = await store.currentVisual(assistant: assistant),
              let preview = NSBitmapImageRep(data: visual), preview.pixelsWide > 100, preview.pixelsWide <= 1440 else {
            log("FAIL Dot connected viewport"); exit(1)
        }
        let originalContext = assistant.configuration.pageContextEnabled
        assistant.configuration.pageContextEnabled = false
        guard await store.currentVisual(assistant: assistant) == nil else { log("FAIL Dot hidden viewport"); exit(1) }
        assistant.configuration.pageContextEnabled = originalContext
        log("PASS Dot captured the connected tab and rejected disabled page access")
        store.runDesk(.clip)
        // The sheet can become key before its asynchronous excerpt arrives.
        // Check the actual editor and focus together before dispatching Return.
        func showsExcerpt(_ view: NSView) -> Bool {
            if let editor = view as? NSTextView, editor.string == selection.1 { return true }
            return view.subviews.contains(where: showsExcerpt)
        }
        await wait("focused clip preview shows the selected text") {
            guard let sheet = window.attachedSheet, sheet.isKeyWindow,
                  let content = sheet.contentView else { return false }
            return showsExcerpt(content)
        }
        let sourceURL = view.pageURL
        sheetKey("\r", code: 36)
        await wait("Save and open dismisses the clip sheet") { window.attachedSheet == nil }
        await wait("saved clip opens the destination") { store.selectedTab.internalPage == .corkboard }
        await wait("clip saves a linked card in the encrypted Corkboard") {
            guard window.attachedSheet == nil, store.selectedTab.internalPage == .corkboard,
                  let library = BrowserProfileResources.allCached.first(where: { $0.library === store.library })?.corkboards,
                  let card = library.current?.items.last else { return false }
            return card.text == "Atlas sample content" && card.sourceURL == sourceURL && !library.hasUnsavedChanges
        }
        store.closeTab(store.selection)
        await wait("close the saved board to resume browsing") { original == store.selection && view.window === window }
        _ = await withCheckedContinuation { reply in
            view.evaluateJavaScript("(() => { const p = document.querySelector('p'); p.innerHTML='Start <span contenteditable>draft</span> end'; window.getSelection().selectAllChildren(p); return true })()") { value, _ in
                reply.resume(returning: value as? Bool)
            }
        }
        let excluded = await AtlasClipSource.excerpt(view)
        guard !excluded.1.contains("draft") else { log("FAIL clip includes editable text"); exit(1) }
        log("PASS clip excludes a nested editable draft")
        guard let desk = menu(), let split = desk.item(withTitle: "Split Screen…"), split.isEnabled else {
            log("FAIL split menu action"); exit(1)
        }
        desk.performActionForItem(at: desk.index(of: split))
        await wait("Workspace menu presents the split picker") { store.showSplitPicker && window.attachedSheet != nil }
        try? await Task.sleep(for: .milliseconds(350))
        store.showSplitPicker = false
        await wait("cancelling the split picker leaves the website intact") {
            window.attachedSheet == nil && window.isKeyWindow && store.selectedTab.webView === view && !store.splitActive
        }
        await checkClipboard(store)
    }

    static func checkSplit(_ store: BrowserStore, first: BrowserTab, second: BrowserTab, root: String) async {
        guard let window = store.browserWindow, let left = first.webView, let right = second.webView,
              store.setSplitPanes([first.id, second.id]) else { log("FAIL begin split"); exit(1) }
        func mounted(_ views: [NCChromiumView]) -> Bool {
            var frames = [CGRect]()
            for view in views {
                guard view.window === window, view.browserReady else { return false }
                let frame = view.convert(view.bounds, to: nil)
                guard frame.width > 100, frame.height > 60, !frames.contains(where: { $0.intersects(frame) }) else { return false }
                frames.append(frame)
            }
            return NCChromiumRuntime.liveBrowserCount() == views.count
        }
        func click(_ view: NCChromiumView) async {
            // A mounted NSView can report its final bounds before AppKit routes
            // clicks to it. Check the actual target, then send a single click.
            func point() -> NSPoint { view.convert(NSPoint(x: 32, y: 30), to: nil) }
            await wait("split pane accepts the click") {
                window.isKeyWindow && NSApp.isActive && mounted([left, right]) &&
                    window.contentView?.hitTest(point()) === view
            }
            let location = point()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(1) }
                window.sendEvent(event)
            }
        }
        await wait("two live split surfaces") { mounted([left, right]) }
        await click(left)
        await wait("click focuses left browser and selects its address") {
            store.selection == first.id && window.firstResponder === left
        }
        store.navigateToURL(root + "/check")
        await wait("only the selected pane navigates") {
            first.title == "Check" && first.canGoBack && !first.isLoading && second.title == "Two"
        }
        left.goBack()
        await wait("split pane Back restores just that page") {
            first.url == root + "/first" && first.title == "One" && !first.isLoading && second.url == root + "/second"
        }
        await click(right)
        await wait("click selects right pane without replacing the left") {
            store.selection == second.id && window.firstResponder === right && first.webView === left
        }
        let third = store.newTab(url: root + "/first", select: false)
        let fourth = store.newTab(url: root + "/second", select: false)
        store.setSplitPanes([first.id, second.id, third.id, fourth.id])
        await wait("four independent Chromium surfaces in a grid") {
            guard let a = third.webView, let b = fourth.webView else { return false }
            return mounted([left, right, a, b]) && third.title == "One" && fourth.title == "Two"
        }
        store.closeTab(fourth.id)
        await wait("three panes reflow after close") {
            guard let a = third.webView else { return false }
            return mounted([left, right, a]) && store.splitPaneIDs.count == 3
        }
        store.closeTab(third.id)
        await wait("original pair survives without recreation") {
            mounted([left, right]) && first.webView === left && second.webView === right
        }
        store.endSplit()
    }

    static func run(_ store: BrowserStore) async {
        guard !started else { return }
        started = true
        guard let port = UInt16(ProcessInfo.processInfo.environment["ATLAS_FIXTURE_PORT"] ?? ""),
              let run = Bundle.main.object(forInfoDictionaryKey: "AtlasTestRun") as? String,
              EncryptedVault.applicationDirectory.lastPathComponent == "atlas-ui-test-" + run,
              UUID(uuidString: run) != nil,
              Bundle.main.bundleIdentifier?.hasPrefix("test.local.atlas.isolated.") == true
        else { exit(4) }
        let root = "http://127.0.0.1:\(port)"
        await wait("launch window registered for menu commands") {
            BrowserCommandTarget.shared.browser(in: store.browserWindow) === store
        }
        if #available(macOS 15, *) {
            let input = PreparedMarkdown.Input(text: "## Atlas\n\nA **formatted** reply.\n\n- First\n- Second", citations: [])
            let prepared = try? await PreparedMarkdown.prepare(input, forDot: true, structured: true)
            guard let document = prepared?.structured, let view = DotTextual.render(document) else {
                log("FAIL Textual loading"); exit(1)
            }
            let host = NSHostingView(rootView: view.frame(width: 290, alignment: .leading))
            // Textual populates its document on first appearance. Exercise
            // that lifecycle in an attached view without changing key windows.
            host.frame = NSRect(x: -320, y: 0, width: 290, height: 300)
            store.browserWindow?.contentView?.addSubview(host)
            defer { host.removeFromSuperview() }
            await wait("Textual renders a structured reply in the signed app") {
                host.layoutSubtreeIfNeeded()
                return host.fittingSize.height > 45
            }
        }
        // Construct both panels without opening a dialog or accessing any files.
        for audio in [false, true] {
            let panel = DotSkillFiles.attachmentPanel(audio: audio)
            guard panel.canChooseFiles, !panel.canChooseDirectories,
                  !panel.allowsMultipleSelection, !panel.resolvesAliases,
                  !panel.allowedContentTypes.isEmpty else {
                log("FAIL Dot attachment selection policy"); exit(1)
            }
        }
        log("PASS Dot document and audio pickers allow only a single file")
        await checkCloseTab(store)
        await checkProfileMenu(store)
        await checkIsland(store)
        await checkWhiteboard(store)
        let first = store.selectedTab
        store.navigateToURL(root + "/first")
        await wait("SwiftUI page in native Meridian window") {
            !first.isLoading && first.title == "One" && first.webView?.window?.isVisible == true && first.webView?.browserReady == true
        }
        guard let initialPage = first.webView else { exit(1) }
        await checkDesk(store, view: initialPage)
        let second = store.newTab(url: root + "/second")
        await wait("second SwiftUI tab") { second.title == "Two" && second.webView?.browserReady == true && !second.isLoading }
        await checkSplit(store, first: first, second: second, root: root)
        store.select(first.id)
        await wait("restore existing surface on tab switch") {
            first.webView?.window != nil && second.webView?.window == nil && NCChromiumRuntime.liveBrowserCount() == 2
        }
        try? await Task.sleep(for: .milliseconds(350))
        if let number = first.webView?.window?.windowNumber, number > 0 { log("FIXTURE_WINDOW=\(number)") }
        let oldHistory = store.library.history.count
        log("FIXTURE_STOP_HOST")
        await wait("both tabs preserved after service exit") {
            first.engineConnection == .interrupted && second.engineConnection == .interrupted &&
            !first.isLoading && first.title == "One" && second.title == "Two" &&
            first.url == root + "/first" && second.url == root + "/second" &&
            store.library.history.count == oldHistory && store.tabs.count == 2
        }
        store.retryPage()
        await wait("async restart state") { first.engineConnection == .restarting }
        await wait("explicit tab recovery without background replay", seconds: 25) {
            first.engineConnection == .connected && first.webView?.browserReady == true &&
              !first.isLoading && first.error == nil && second.engineConnection == .interrupted &&
              NCChromiumRuntime.liveBrowserCount() == 1
        }
        store.select(second.id)
        await wait("preserved second tab still selectable") { second.webView?.window != nil }
        store.retryPage()
        await wait("second tab reconnected") {
            !second.isLoading && second.engineConnection == .connected && second.title == "Two" && NCChromiumRuntime.liveBrowserCount() == 2
        }
        store.closeTab(second.id)
        await wait("tab closure") { store.tabs.count == 1 && store.selection == first.id && NCChromiumRuntime.liveBrowserCount() == 1 }
        log("FIXTURE_QUIT")
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { NSApp.terminate(nil) }
    }
}
#endif
