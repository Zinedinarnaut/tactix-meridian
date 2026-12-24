import AppKit
import Testing
@testable import Atlas

@MainActor @Suite("Corkboards, mind maps and web clips")
struct PinboardTests {
    private func makeVault() -> EncryptedVault {
        EncryptedVault(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("test-pinboard-" + UUID().uuidString), keyStore: MemoryVaultKeyStore())
    }

    @Test func threadTracksMoveUndoDuplicateAndDelete() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault, mode: .corkboard)
        library.load()
        let editor = BoardEditor(library: library)
        editor.createSticky(color: .yellow)
        editor.createSticky(color: .pink)
        let a = try #require(editor.items.first)
        let b = try #require(editor.items.last)
        #expect(a.id != b.id && !a.rect.intersects(b.rect))
        editor.beginConnection(from: a)
        editor.connect(to: b)
        #expect(editor.items.first?.threads == [b.id])
        editor.nudge(12, 5)
        #expect(editor.items.first?.pinPoint.x == a.pinPoint.x + 12)
        #expect(editor.items.first?.threads == [b.id])
        library.flush()
        let reopened = BoardLibrary(vault: vault, mode: .corkboard)
        reopened.load()
        #expect(reopened.current?.items == editor.items)

        editor.selectAll()
        editor.duplicate()
        let copy = editor.selected
        #expect(copy.count == 2)
        let copyEnd = try #require(copy.last)
        #expect(copy.first?.threads == [copyEnd.id])
        editor.selection = [b.id]
        editor.remove()
        #expect(editor.items.first?.threads == nil)
        editor.undo()
        #expect(editor.items.first?.threads == [b.id])
        editor.beginConnection(from: b)
        editor.connect(to: a)
        #expect(editor.items.first?.threads == nil)
        let png = try BoardRenderer.png(editor.items, mode: .corkboard)
        #expect(NSImage(data: png) != nil)
        library.flush()
    }

    @Test func mapEditingKeepsSurvivorsAndRejectsCycles() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault, mode: .mindMap)
        library.load()
        let editor = BoardEditor(library: library)
        editor.addTopic(.independent)
        let a = try #require(editor.selectedNode)
        editor.addTopic(.child)
        let b = try #require(editor.selectedNode)
        editor.addTopic(.child)
        let c = try #require(editor.selectedNode)
        editor.addTopic(.sibling)
        let d = try #require(editor.selectedNode)
        #expect(b.parentID == a.id && c.parentID == b.id && d.parentID == b.id)
        editor.beginConnection(from: a)
        editor.connect(to: c)
        #expect(editor.issue != nil)
        #expect(editor.items.first?.parentID == nil)
        editor.selection = [b.id]
        editor.remove()
        #expect(editor.items.filter { $0.parentID == a.id }.count == 2)
        editor.undo()
        #expect(editor.items.filter { $0.parentID == b.id }.count == 2)
        editor.beginConnection(from: d)
        editor.connect(to: a)
        #expect(editor.items.last?.parentID == a.id)
        editor.arrangeNodes()
        assertNoOverlap(editor.items)
        library.flush()
        #expect(library.addMindMap(title: "Launch", branches: ["Product", "Research", "Test", "", "  ", "Release"]))
        #expect(library.boards.count == 2)
        #expect(library.current?.items.count == 5)
        assertNoOverlap(editor.items)
        let pdf = try BoardRenderer.pdf(editor.items, mode: .mindMap)
        #expect(!pdf.isEmpty)
        let reopened = BoardLibrary(vault: vault, mode: .mindMap)
        reopened.load()
        #expect(reopened.current?.items == library.current?.items)
    }

    @Test func clipAssetsAreIsolatedPerModeAndSourceMustBeSafe() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let image = try BoardRenderer.png([BoardGraph.topic("Source", parent: nil, color: .pink)])
        let modes: [BoardMode] = [.whiteboard, .corkboard, .mindMap]
        for mode in modes {
            let library = BoardLibrary(vault: vault, mode: mode)
            library.load()
            #expect(library.current?.items.isEmpty == true)
            let unsafe = AtlasWebClip(title: "Invalid", url: "file:///bad", text: "private", image: nil)
            #expect(!library.addClip(unsafe))
            let clip = AtlasWebClip(title: mode.name, url: "https://example.org/article", text: "Quote", image: image)
            #expect(library.addClip(clip))
            #expect(library.current?.items.count == 1)
            #expect(!library.hasUnsavedChanges)
        }
        for mode in modes {
            let library = BoardLibrary(vault: vault, mode: mode)
            library.load()
            let card = try #require(library.current?.items.first)
            #expect(card.sourceTitle == mode.name)
            #expect(card.image == image)
            #expect(card.source?.host == "example.org")
            #expect(card.text == "Quote")
            library.commit([])
            library.flush()
        }
    }

    @Test func inlineTopicEditingAndClipInspectionUseTheCanvas() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let library = BoardLibrary(vault: vault, mode: .mindMap)
        library.load()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 960, height: 550),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = BoardEditor(library: library)
        let canvas = BoardCanvas(editor: editor)
        window.contentView = canvas
        editor.refreshDocument()
        editor.addTopic(.independent)
        let root = try #require(editor.selectedNode)
        let field = try #require(canvas.textEditor)
        field.string = "My Atlas"
        canvas.textDidChange(Notification(name: NSText.didChangeNotification, object: field))
        let handled = canvas.textView(field, doCommandBy: #selector(NSResponder.insertTab(_:)))
        #expect(handled)
        #expect(editor.items.first?.text == "My Atlas")
        #expect(editor.selectedNode?.parentID == root.id)
        canvas.endLabel()
        editor.undo()
        #expect(editor.items.count == 1)
        let clip = AtlasWebClip(title: "Page", url: "https://example.org", text: "Read me", image: nil)
        #expect(library.addClip(clip))
        editor.revealClip()
        let card = try #require(editor.selectedNode)
        #expect(card.kind == .clip)
        #expect(card.parentID == root.id)
        let point = canvas.convert(editor.screen(card.center), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 1, clickCount: 2, pressure: 1))
        canvas.mouseDown(with: event)
        #expect(editor.inspecting?.id == card.id)
    }

    private func assertNoOverlap(_ nodes: [BoardItem]) {
        for i in nodes.indices {
            for j in nodes.indices where j > i { #expect(!nodes[i].rect.intersects(nodes[j].rect)) }
        }
    }
}
