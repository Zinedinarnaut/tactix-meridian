import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Workspace encrypted library")
struct WorkspaceLibraryTests {
    @Test func encryptedLocalCRUDAndProfileScope() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let parent = fixture.vault
        try parent.write("original-canary", key: "other-record")
        let original = try Data(contentsOf: parent.recordURL(for: "other-record"))
        let library = WorkspaceLibrary(vault: parent)
        let report = try library.save(.init(kind: .report, title: "Swift", body: "café canary-421",
                                            tags: " Métal, GPU  ", sources: [fixture.source]))
        let prompt = try library.save(.init(kind: .prompt, body: "Rewrite this\n\n"))
        #expect(prompt.title == "Rewrite this")
        let encrypted = try Data(contentsOf: parent.recordURL(for: WorkspaceLibrary.key))
        #expect(encrypted.range(of: Data("canary-421".utf8)) == nil)
        let reloaded = WorkspaceLibrary(vault: parent)
        #expect(reloaded.items.count == 2)
        #expect(reloaded.list(prompts: false, matching: "cafe metal example.org") == [report])
        #expect(reloaded.list(prompts: true, matching: "rewrite") == [prompt])
        let scoped = WorkspaceLibrary(vault: parent.scopedProfile(UUID()))
        #expect(scoped.items.isEmpty)
        try scoped.save(.init(body: "Another profile"))
        reloaded.reload()
        #expect(reloaded.items.count == 2)
        try reloaded.delete(report)
        #expect(reloaded.items == [prompt])
        #expect(try Data(contentsOf: parent.recordURL(for: "other-record")) == original)
    }

    @Test func overlappingWindowsPreserveIndependentEditsAndRejectStaleChanges() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let left = WorkspaceLibrary(vault: fixture.vault)
        let first = try left.save(.init(body: "initial"))
        let right = WorkspaceLibrary(vault: fixture.vault)
        var change = first
        change.body = "latest"
        let saved = try left.save(change)
        let other = try right.save(.init(body: "another document"))
        #expect(right.items.contains(saved))
        #expect(throws: WorkspaceLibraryError.conflict) { try right.save(first) }
        #expect(throws: WorkspaceLibraryError.conflict) { try right.delete(first) }
        var pinned = other
        pinned.pinned = true
        let pinnedRecord = try right.save(pinned)
        let copy = try right.save(first.duplicate())
        #expect(right.list(prompts: false, matching: "").first == pinnedRecord)
        #expect(copy.id != first.id && copy.body == first.body)
        try left.delete(saved)
        #expect(throws: WorkspaceLibraryError.conflict) { try right.save(saved) }
        #expect(WorkspaceLibrary(vault: fixture.vault).items.count == 2)
    }

    @Test func invalidOrOversizeEntriesCannotReplaceNotebook() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let library = WorkspaceLibrary(vault: fixture.vault)
        let stored = try library.save(.init(body: "kept"))
        #expect(throws: WorkspaceLibraryError.empty) { try library.save(.init(body: " \n ")) }
        #expect(throws: WorkspaceLibraryError.tooLong) { try library.save(.init(body: String(repeating: "😀", count: 40_000))) }
        #expect(library.items == [stored])
        let url = try fixture.vault.recordURL(for: WorkspaceLibrary.key)
        let unreadable = Data(repeating: 0xff, count: 62)
        try unreadable.write(to: url, options: .atomic)
        let broken = WorkspaceLibrary(vault: fixture.vault)
        #expect(broken.loadError != nil)
        #expect(throws: (any Error).self) { try broken.save(.init(body: "overwrite")) }
        #expect(try Data(contentsOf: url) == unreadable)
    }

    @Test func copyAnswerOnlyByExplicitSaveWithTitleAndSafeCitations() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let assistant = fixture.store
        let unsafe = ResearchSource(title: "local", url: URL(string: "file:///tmp/private")!)
        let answer = AssistantMessage(role: .assistant, content: "Answer [1]", research: .init(tool: .web,
                                     sources: [fixture.source, unsafe], swarm: false))
        assistant.messages = [.init(role: .user, content: "Question / number: one?"), answer, .init(role: .user, content: "Next")]
        assistant.showWorkspace(saving: answer)
        let document = try #require(assistant.workspaceRoute?.draft)
        #expect(document.title == "Question / number: one?")
        #expect(document.exportName == "Question number one.md")
        #expect(document.markdown.contains("https://example.org/research"))
        #expect(!document.markdown.contains("file:///"))
        #expect(assistant.makeWorkspace().library.items.isEmpty)
        assistant.draft = "current draft"
        assistant.mode = .agent
        assistant.insertWorkspaceDraft("reusable prompt")
        #expect(assistant.draft == "current draft\n\nreusable prompt")
        #expect(assistant.mode == .chat && assistant.messages.count == 3)
        #expect(fixture.apple.requests.isEmpty && fixture.groq.requests.isEmpty)
    }

    @Test func searchMatchesMessageTextWithoutToolTranscripts() {
        let saved = AssistantConversation(id: UUID(), title: "One chat",
            messages: [.init(role: .assistant, content: "A résumé about Swift"),
                       .init(role: .tool, content: "instrumentation")], updatedAt: Date())
        #expect(WorkspaceSearch.chats([saved], matching: "chat resume").count == 1)
        #expect(WorkspaceSearch.chats([saved], matching: "instrumentation").isEmpty)
        let snippet = WorkspaceSearch.snippet(String(repeating: "filler ", count: 500) + "résumé", query: "resume")
        #expect(snippet.contains("résumé") && snippet.count <= 236)
    }

    @Test func checkboxSourceMapHandlesDuplicatesNestingAndFences() throws {
        var text = "## Plan\r\n\r\n- [ ] Same\r\n  - [x] Same\r\n- [ ] Same\r\n\r\n~~~\r\n- [ ] Code\r\n~~~\r\n> - [ ] Quoted"
        let blocks = MarkdownDocument(text, trackTasks: true).blocks
        guard case .list(_, _, let list) = blocks[1], case .list(_, _, let nested) = list[0].blocks[1],
              case .quote(let quote) = blocks[3], case .list(_, _, let quoted) = quote[0] else {
            Issue.record("Expected a nested checklist"); return
        }
        let nestedTask = try #require(nested[0].task)
        let duplicateTask = try #require(list[1].task)
        let quotedTask = try #require(quoted[0].task)
        nestedTask.toggle(in: &text)
        duplicateTask.toggle(in: &text)
        duplicateTask.toggle(in: &text) // obsolete marker should be ignored
        quotedTask.toggle(in: &text)
        #expect(text == "## Plan\r\n\r\n- [ ] Same\r\n  - [ ] Same\r\n- [x] Same\r\n\r\n~~~\r\n- [ ] Code\r\n~~~\r\n> - [x] Quoted")
        if case .list(_, _, let readonly) = MarkdownDocument(text).blocks[1] { #expect(readonly[0].task == nil) }
    }
}
