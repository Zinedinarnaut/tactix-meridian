import AppKit
import Testing
@testable import Atlas

@MainActor @Suite("Whiteboard clipboard and local files", .serialized)
struct BoardMediaTests {
    @Test func groupRoundTripUsesNewIDsAndInteroperableFormats() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let editor = fixture.editor
        let group = UUID()
        let label = BoardItem(kind: .note, rect: .init(x: 0, y: 0, width: 100, height: 100), text: "Idea", group: group)
        let shape = BoardItem(kind: .ellipse, rect: .init(x: 120, y: 0, width: 100, height: 100), group: group)
        editor.commit([label, shape])
        editor.selectAll()
        try #require(editor.copySelection(to: fixture.pasteboard))
        #expect(fixture.pasteboard.string(forType: .string) == "Idea")
        #expect(fixture.pasteboard.data(forType: .png) != nil)
        editor.paste(fixture.pasteboard, at: .init(x: 400, y: 310))
        try #require(editor.items.count == 4 && editor.selected.count == 2)
        #expect(Set(editor.items.map(\.id)).count == 4)
        #expect(editor.selected[0].group == editor.selected[1].group)
        #expect(editor.selected[0].group != group && editor.selected[0].group != nil)
        #expect(editor.selected.boardBounds.midX == 400 && editor.selected.boardBounds.midY == 310)
        editor.undo()
        #expect(editor.items == [label, shape])
    }

    @Test func refusesUnsafeSelectionAndOversizeText() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let editor = fixture.editor
        let clipboard = fixture.pasteboard
        let type = NSPasteboard.PasteboardType("com.ziz.native-atlas.whiteboard.items.v1")
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        for bad in [BoardItem(kind: .image, rect: r, image: Data([1, 2])),
                    BoardItem(kind: .pen, rect: r, points: [.init(x: 1e15, y: 1)]),
                    BoardItem(kind: .text, rect: r, fontSize: 1e10),
                    BoardItem(kind: .rectangle, rect: .zero)] {
            editor.issue = nil
            clipboard.clearContents()
            clipboard.setData(try JSONEncoder().encode([bad]), forType: type)
            editor.paste(clipboard)
            #expect(editor.items.isEmpty && editor.issue != nil)
        }
        clipboard.clearContents()
        clipboard.setString(String(repeating: "A", count: 65537), forType: .string)
        editor.paste(clipboard)
        #expect(editor.items.isEmpty)
        clipboard.clearContents()
        clipboard.setString("https://example.invalid/resource.png", forType: .URL)
        editor.paste(clipboard)
        #expect(editor.items.first?.kind == .text)
        #expect(editor.items.first?.text == "https://example.invalid/resource.png")
    }

    @Test func embeddedImageDoesNotDependOnFile() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let editor = fixture.editor
        let url = fixture.directory.appendingPathComponent("diagram.png")
        let input = BoardItem(kind: .rectangle, rect: .init(x: 0, y: 0, width: 1400, height: 460), color: .blue)
        try BoardRenderer.png([input]).write(to: url)
        editor.insertImage(from: url, at: .init(x: 125, y: -20))
        try await fixture.wait { !editor.items.isEmpty || editor.issue != nil }
        try FileManager.default.removeItem(at: url)
        let item = try #require(editor.selected.first)
        #expect(item.rect.midX == 125 && item.rect.midY == -20 && item.rect.width <= 520)
        let data = try #require(item.image)
        #expect(data.count <= 3 * 1024 * 1024)
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(max(rep.pixelsWide, rep.pixelsHigh) <= 2048)
        #expect(editor.copySelection(to: fixture.pasteboard))
        editor.paste(fixture.pasteboard)
        #expect(editor.items.count == 2)
    }

    @Test func remoteAndSymbolicFilesAreRejected() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let editor = fixture.editor
        let url = fixture.directory.appendingPathComponent("diagram.png")
        let alias = fixture.directory.appendingPathComponent("link.png")
        let input = BoardItem(kind: .rectangle, rect: .init(x: 0, y: 0, width: 70, height: 60))
        try BoardRenderer.png([input]).write(to: url)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
        let remote = try #require(URL(string: "https://example.invalid/image.png"))
        for untrusted in [remote, alias] {
            editor.issue = nil
            editor.insertImage(from: untrusted, at: .zero)
            try await fixture.wait { !editor.items.isEmpty || editor.issue != nil }
            #expect(editor.items.isEmpty && editor.issue != nil)
        }
    }

    @MainActor private struct Fixture {
        let editor: BoardEditor
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        init() {
            let vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
            editor = BoardEditor(library: BoardLibrary(vault: vault))
            editor.library.load()
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done())
        }
        func close() {
            editor.library.flush()
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
