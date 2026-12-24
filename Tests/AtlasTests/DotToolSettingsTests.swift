import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot tools in Settings", .serialized)
struct DotToolSettingsTests {
    @Test func opensInExistingSettingsTabAndStaysOutOfPrivateWindows() throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let library = LibraryStore(directory: fixture.temp, vault: fixture.vault)
        let browser = BrowserStore(restoreSession: false, library: library, resourceDefaults: fixture.defaults)
        let other = BrowserStore(isPrivate: true, library: library, resourceDefaults: fixture.defaults)
        defer { browser.closeWindow(); other.closeWindow() }
        browser.openSettings(.assistant)
        let existing = browser.selection
        browser.openSettings(.dotTools)
        #expect(browser.settingsCategory == .dotTools)
        #expect(browser.selectedTab.internalPage == .settings && browser.selection == existing)
        #expect(!browser.tabs.contains { $0.internalPage == .dot })
        other.openSettings(.dotTools)
        #expect(other.tabs.count == 1 && other.selectedTab.internalPage == nil)
    }

    @Test func useOnlyStagesAvailableToolsAndPreservesTheDraft() throws {
        let fixture = try WorkspaceFixture()
        let dot = DotStore(vault: fixture.vault)
        dot.start(assistant: fixture.store)
        defer { dot.stop(); fixture.clean() }
        let draft = DotDraft()
        draft.text = "Keep this draft"
        let plugin = try #require(dot.additions.plugins.first)
        let skill = try #require(plugin.skills.first)
        let selection = DotLibraryChoice.skill(skill)
        dot.additions.toggle(plugin)
        #expect(!selection.prepare(draft: draft, dot: dot))
        dot.additions.toggle(plugin)
        #expect(selection.prepare(draft: draft, dot: dot))
        #expect(draft.skill == skill && draft.focused)

        let tool = DotMCPTool(name: "echo", description: "Echo", inputSchema: "{}")
        let server = DotServer(id: UUID(), name: "Test", endpoint: URL(string: "https://example.org/mcp")!, token: nil, tools: [tool])
        try dot.additions.save(server)
        let choice = DotLibraryChoice.mcp(.init(serverID: server.id, tool: tool))
        draft.fromCloud = true
        #expect(!choice.prepare(draft: draft, dot: dot))
        #expect(draft.skill == skill && draft.mcp == nil)
        draft.fromCloud = false
        draft.options = .init(tool: .web, keywords: "unsent question")
        #expect(!choice.prepare(draft: draft, dot: dot))
        #expect(draft.options.keywords == "unsent question")
        draft.options = .init()
        #expect(choice.prepare(draft: draft, dot: dot))
        #expect(draft.mcp?.tool == tool && draft.skill == nil)
        #expect(draft.text == "Keep this draft" && draft.pendingHomeMessage == nil)
        #expect(!draft.actions.active && !dot.isRunning)
        dot.additions.remove(server)
        #expect(!choice.prepare(draft: DotDraft(), dot: dot))
        dot.stop()
        #expect(!selection.prepare(draft: DotDraft(), dot: dot))
    }

    @Test func fileSelectionPreviewsWithoutInstallingAndBoundsReads() async throws {
        let fixture = try WorkspaceFixture()
        let dot = DotStore(vault: fixture.vault)
        dot.start(assistant: fixture.store)
        defer { dot.stop(); fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.temp, withIntermediateDirectories: true)
        let url = fixture.temp.appendingPathComponent("SKILL.md")
        let source = "---\nname: proof-test\ndescription: Check prose\n---\nRead the draft carefully."
        try Data(source.utf8).write(to: url)
        guard case .skill(let skill) = try await DotLibraryImport.read(url, skill: true) else {
            Issue.record("Expected a skill preview")
            return
        }
        #expect(skill.name == "proof-test" && !dot.additions.skills.contains(skill))
        let plugin = DotPlugin(name: "Example", description: "Test plugin", skills: [skill])
        let file = fixture.temp.appendingPathComponent("plugin.json")
        try JSONEncoder().encode(plugin).write(to: file)
        guard case .plugin(let preview) = try await DotLibraryImport.read(file, skill: false) else {
            Issue.record("Expected a plugin preview")
            return
        }
        #expect(preview == plugin && !dot.additions.plugins.contains(plugin))
        try Data(repeating: 32, count: 262_145).write(to: url)
        await #expect(throws: AssistantError.self) { try await DotLibraryImport.read(url, skill: true) }
    }
}
