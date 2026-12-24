import AppKit
import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Atlas notebook", .serialized)
struct NotebookTests {
    private func makeVault() -> EncryptedVault {
        EncryptedVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(
            "notebook-" + UUID().uuidString), keyStore: MemoryVaultKeyStore())
    }

    @Test func autosaveSearchAndProfileIsolation() async throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let store = AtlasNotebookStore(vault: vault)
        store.load()
        let page = try #require(store.current)
        store.updateTitle("Hiking plans", for: page.id)
        store.toggleBookmark(page.id)
        let content = NotebookText(text: "Take the blue trail", runs: [
            .init(range: .init(location: 9, length: 4), styles: [.bold, .highlight])])
        store.edit(content, for: page.id)
        for _ in 0..<50 where store.hasUnsavedChanges { try await Task.sleep(for: .milliseconds(40)) }
        #expect(!store.hasUnsavedChanges)
        let data = try Data(contentsOf: vault.recordURL(for: AtlasNotebookStore.key))
        #expect(data.range(of: Data("blue trail".utf8)) == nil)
        let reopened = AtlasNotebookStore(vault: vault)
        reopened.load()
        #expect(reopened.current?.body == content)
        reopened.add()
        #expect(reopened.pages.count == 2)
        #expect(reopened.matches("hiking TRAIL", bookmarksOnly: true).map(\.id) == [page.id])
        reopened.step(-1)
        #expect(reopened.current?.id == page.id)
        reopened.delete(page.id)
        #expect(reopened.pages.count == 1 && reopened.current?.id != page.id)
        let separate = AtlasNotebookStore(vault: vault.scopedProfile(UUID()))
        separate.load()
        #expect(separate.pages.count == 1 && separate.current?.id != reopened.current?.id)
    }

    @Test func clipsPreserveSourcesAndRemoveOnlyTheirOwnImages() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let store = AtlasNotebookStore(vault: vault)
        let data = Data("test-only image contents".utf8)
        var clip = AtlasWebClip(title: "Example", url: "https://example.org/hello", text: "Selection", image: data)
        #expect(store.addClip(clip))
        let first = try #require(store.current)
        clip.url = "https://example.net"
        #expect(store.addClip(clip))
        let second = try #require(store.current)
        let reopened = AtlasNotebookStore(vault: vault)
        reopened.load()
        #expect(reopened.matches("example.org", bookmarksOnly: false).first?.source == first.source)
        #expect(reopened.picture(first.id) == data && reopened.picture(second.id) == data)
        reopened.delete(first.id)
        #expect(reopened.picture(first.id) == nil && reopened.picture(second.id) == data)
        clip.url = "file:///private"
        #expect(!reopened.addClip(clip))
        clip.url = "https://test@example.org"
        #expect(!reopened.addClip(clip))
        #expect(reopened.pages.count == 1)
    }

    @Test func racingRevisionAndUnreadableFileArePreserved() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let writer = AtlasNotebookStore(vault: vault), stale = AtlasNotebookStore(vault: vault)
        writer.load()
        stale.load()
        writer.add()
        let file = try vault.recordURL(for: AtlasNotebookStore.key)
        let original = try Data(contentsOf: file)
        stale.add()
        #expect(stale.hasUnsavedChanges && stale.errorMessage != nil)
        let unchanged = try Data(contentsOf: file)
        #expect(unchanged == original)
        try Data([0]).write(to: file)
        let reader = AtlasNotebookStore(vault: vault)
        reader.load()
        reader.add()
        reader.flush()
        #expect(reader.errorMessage != nil && reader.current == nil)
        let damaged = try Data(contentsOf: file)
        #expect(damaged == Data([0]))
    }

    @Test func stylesPreserveUnicodeAndRejectInvalidRanges() {
        let value = "🦋 over the waterfall"
        let styles = Set(NotebookStyle.allCases)
        let body = NotebookText(text: value, runs: [.init(range: (value as NSString).range(of: "waterfall"), styles: styles)])
        #expect(NotebookTypography.read(NotebookTypography.render(body)) == body)
        let bad = NotebookText(text: "short", runs: [.init(range: NSRange(location: 4, length: Int.max), styles: styles)])
        #expect(!bad.valid)
    }

    @Test func nativeEditsKeepFocusAndApplyStyles() async throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let store = AtlasNotebookStore(vault: vault)
        store.load()
        let controller = NotebookFormatController()
        let page = try #require(store.current)
        let view = NotebookEditor(value: page.body, controller: controller,
                                  onEdit: { store.edit($0, for: page.id) }).frame(width: 460, height: 300)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let surface = try #require(controller.editor)
        window.makeFirstResponder(surface)
        for character in "A complete sentence." {
            surface.insertText(String(character), replacementRange: surface.selectedRange())
        }
        #expect(store.current?.body.text == "A complete sentence.")
        let range = NSRange(location: 2, length: 8)
        surface.setSelectedRange(range)
        controller.toggle(.highlight)
        #expect(store.current?.body.runs.first?.range == range)
        #expect(store.current?.body.runs.first?.styles == [.highlight])
        #expect(window.firstResponder === surface)
        store.flush()
    }
}
