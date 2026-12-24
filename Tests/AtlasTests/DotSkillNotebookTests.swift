import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot Notebook skills")
struct DotSkillNotebookTests {
    private func makeVault() -> EncryptedVault {
        EncryptedVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(
            "dot-notebook-" + UUID().uuidString), keyStore: MemoryVaultKeyStore())
    }

    @Test func excerptIsBoundedAndDoesNotLeakClipMetadata() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let notebook = AtlasNotebookStore(vault: vault)
        let text = String(repeating: "🌱", count: 2_000)
        let clip = AtlasWebClip(title: "Notes", url: "https://example.org/hidden", text: text, image: Data([1]))
        #expect(notebook.addClip(clip))
        let page = try #require(notebook.current)
        let excerpt = DotSkillNotebookExcerpt(page)
        #expect(excerpt.shortened)
        #expect(excerpt.title == "Notes")
        #expect(excerpt.text == String(repeating: "🌱", count: 1_498))
        #expect(excerpt.problem(in: notebook) == nil)
        notebook.edit(.init(text: "Changed"), for: page.id)
        #expect(excerpt.problem(in: notebook) != nil)
        notebook.flush()
    }

    @Test func excludesBlankSensitiveAndDeletedPages() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let notebook = AtlasNotebookStore(vault: vault)
        notebook.load()
        let page = try #require(notebook.current)
        #expect(DotSkillNotebookExcerpt(page).problem(in: notebook) != nil)
        notebook.edit(.init(text: "token=example"), for: page.id)
        let sensitive = try #require(notebook.current)
        #expect(DotSkillNotebookExcerpt(sensitive).problem(in: notebook) != nil)
        notebook.edit(.init(text: "Share this paragraph"), for: page.id)
        let approved = try #require(notebook.current)
        let excerpt = DotSkillNotebookExcerpt(approved)
        #expect(excerpt.problem(in: notebook) == nil)
        notebook.delete(page.id)
        #expect(excerpt.problem(in: notebook) != nil)
    }

    @Test func savesReviewedResponsePreservingDraftAndSelection() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let notebook = AtlasNotebookStore(vault: vault)
        notebook.load()
        let page = try #require(notebook.current)
        notebook.edit(.init(text: "Still editing"), for: page.id)
        notebook.toggleBookmark(page.id)
        let sources = [
            ResearchSource(title: "Blocked", url: URL(string: "file:///private")!),
            ResearchSource(title: "Reference", url: URL(string: "https://example.org/guide")!)
        ]
        let message = AssistantMessage(role: .assistant, content: "# Notes\n\n**Check** [2]",
                                       research: .init(tool: .web, sources: sources, swarm: false))
        let note = DotSkillNotebookNote(message)
        #expect(note.title == "Notes")
        #expect(note.text == "Notes\n\nCheck [2]\n\n[2] https://example.org/guide")
        #expect(notebook.pages.count == 1)
        #expect(notebook.appendPage(title: "Reviewed title", text: note.text))
        let reloaded = AtlasNotebookStore(vault: vault)
        reloaded.load()
        #expect(reloaded.selected == page.id)
        #expect(reloaded.current?.body.text == "Still editing")
        #expect(reloaded.current?.saved == true)
        #expect(reloaded.pages.count == 2)
        #expect(reloaded.pages.last?.title == "Reviewed title")
        #expect(reloaded.pages.last?.body.text == note.text)
    }

    @Test func staleAndLockedNotebooksNeverStageAnInsertion() throws {
        let vault = makeVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let locked = AtlasNotebookStore(vault: vault.scopedProfile(UUID()))
        #expect(!locked.appendPage(title: "Draft", text: "Keep out"))
        #expect(locked.pages.isEmpty)
        let active = AtlasNotebookStore(vault: vault), stale = AtlasNotebookStore(vault: vault)
        stale.load()
        #expect(active.appendPage(title: "First", text: "Original"))
        #expect(!stale.appendPage(title: "Second", text: "Conflict"))
        #expect(stale.pages.count == 1 && !stale.hasUnsavedChanges)
        let reloaded = AtlasNotebookStore(vault: vault)
        reloaded.load()
        #expect(reloaded.pages.count == 2)
        #expect(reloaded.pages.last?.body.text == "Original")
    }
}
