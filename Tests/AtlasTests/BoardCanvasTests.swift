import AppKit
import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Whiteboard canvas", .serialized)
struct BoardCanvasTests {
    @Test func canvasGestures() throws {
        let fixture = BoardTestFixture()
        defer { fixture.close() }
        let editor = BoardEditor(library: fixture.library)
        let canvas = BoardCanvas(editor: editor)
        let window = fixture.window
        window.contentView = canvas
        editor.refreshDocument()
        #expect(editor.tool == .pen)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            let point = canvas.convert(editor.screen(.init(x: x, y: y)), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func drag(_ x: CGFloat, _ y: CGFloat, _ x1: CGFloat, _ y1: CGFloat) throws {
            canvas.mouseDown(with: try event(.leftMouseDown, x, y))
            canvas.mouseDragged(with: try event(.leftMouseDragged, x1, y1))
            canvas.mouseUp(with: try event(.leftMouseUp, x1, y1))
        }
        editor.pickMarker(.red)
        try drag(-120, 0, 120, 0)
        let line = try #require(editor.items.first)
        #expect(line.color == .red && line.kind == .pen && line.points.count == 2)
        editor.choose(.eraser)
        try drag(0, -70, 0, 70)
        #expect(editor.items.count == 2)
        #expect(!editor.items.contains { $0.contains(.zero, tolerance: 1) })
        editor.undo()
        #expect(editor.items == [line])
        editor.redo()
        #expect(editor.items.count == 2)
        editor.choose(.pen)
        try drag(0, 50, 0, 50)
        #expect(editor.items.last?.points.count == 1)
        editor.choose(.rectangle)
        try drag(-170, 100, 30, 175)
        #expect(editor.items.last?.rect.size == CGSize(width: 200, height: 75))
        try drag(-90, 120, -69, 140)
        #expect(editor.items.last?.rect.origin == CGPoint(x: -149, y: 120))
        editor.choose(.text)
        try drag(-80, -140, -80, -140)
        let field = try #require(canvas.textEditor)
        field.string = "Write freely"
        canvas.textDidChange(Notification(name: NSText.didChangeNotification, object: field))
        canvas.endLabel()
        #expect(editor.items.last?.text == "Write freely")
        editor.undo()
        #expect(editor.items.last?.kind == .rectangle)
        editor.selectAll()
        let count = editor.items.count
        editor.group(true)
        #expect(editor.members(of: line).count == 1)
        #expect(editor.members(of: editor.items[0]).count == count)
        editor.duplicate()
        #expect(editor.items.count == 2*count && editor.selection.count == count)
        editor.toggleLock()
        editor.remove()
        #expect(editor.items.count == 2*count)
        let pixel = CGPoint(x: 132, y: 90)
        let before = editor.world(pixel)
        editor.zoom(2, anchor: pixel)
        #expect(editor.world(pixel) == before)
    }

    @Test func boardChangeDiscardsStaleGesture() throws {
        let fixture = BoardTestFixture()
        defer { fixture.close() }
        let editor = BoardEditor(library: fixture.library)
        let canvas = BoardCanvas(editor: editor)
        fixture.window.contentView = canvas
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 160, y: 70), modifierFlags: [], timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        canvas.mouseDown(with: event)
        fixture.library.create(title: "Another board", items: [])
        canvas.mouseUp(with: event)
        #expect(editor.items.isEmpty)
    }

    @Test func boardLayout() async throws {
        for width in [1180, 860, 490] {
            let fixture = BoardTestFixture(width: CGFloat(width))
            defer { fixture.close() }
            let content = AtlasWhiteboardView(library: fixture.library)
                .environment(\.colorScheme, width == 860 ? .dark : .light)
            let host = NSHostingView(rootView: content)
            let window = fixture.window
            window.contentView = host
            host.frame.size = CGSize(width: width, height: 550)
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            #expect(abs(host.bounds.width - CGFloat(width)) < 1)
            #expect(host.hitTest(center) is BoardCanvas)
            guard let path = ProcessInfo.processInfo.environment["ATLAS_WHITEBOARD_PREVIEW"] else { continue }
            host.displayIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("board-\(width).png"))
        }
    }

    @MainActor private struct BoardTestFixture {
        let vault = EncryptedVault(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString), keyStore: MemoryVaultKeyStore())
        let library: BoardLibrary
        let window: NSWindow
        init(width: CGFloat = 920) {
            library = BoardLibrary(vault: vault)
            library.load()
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 550), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
        }
        func close() {
            window.close()
            library.flush()
            try? FileManager.default.removeItem(at: vault.directory)
        }
    }
}
