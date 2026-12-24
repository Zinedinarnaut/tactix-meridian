import Foundation
import Testing
import SwiftUI
@testable import Atlas

@MainActor @Suite("Dot skill integrations", .serialized)
struct DotSkillIntegrationTests {
    @Test func gitHubFailureUsesOnlyTrustedEndpointsAndRealFailedSteps() throws {
        let repo = "openai/skills"
        let request = try DotWorkflowFailure.request(repository: repo)
        #expect(request.url?.absoluteString == "https://api.github.com/repos/openai/skills/actions/runs?status=failure&per_page=1")
        #expect(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Authorization") == nil)
        for invalid in ["owner/..", "owner/repo?token=a", "owner/repo/extra", "https://example.org"] {
            #expect(throws: AssistantError.self) { _ = try DotWorkflowFailure.request(repository: invalid) }
        }
        let id = try DotWorkflowFailure.latest(Data(#"{"workflow_runs":[{"id":55,"conclusion":"failure","jobs_url":"https://invalid.example"}]}"#.utf8))
        #expect(try DotWorkflowFailure.request(repository: repo, runID: id).url?.host == "api.github.com")
        let jobs = Data(#"{"jobs":[{"name":"Tests","conclusion":"failure","steps":[{"name":"Install","conclusion":"success"},{"name":"Check","conclusion":"failure"}]}]}"#.utf8)
        let result = try DotWorkflowFailure.report(repository: repo, runID: id, data: jobs)
        #expect(result.excerpt.contains("Tests") && result.excerpt.contains("Check") && !result.excerpt.contains("Install"))
        #expect(result.source.publicURL?.absoluteString == "https://github.com/openai/skills/actions/runs/55")
        #expect(throws: AssistantError.self) { _ = try DotWorkflowFailure.latest(Data(#"{"workflow_runs":[]}"#.utf8)) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderSkillReview() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        let library = LibraryStore(directory: f.temp, vault: f.vault)
        let browser = BrowserStore(restoreSession: false, library: library)
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        defer { browser.closeWindow(); dot.stop(); f.clean() }
        for name in ["browse", "research", "pdf", "github-ci"] {
            let skill = try #require(dot.additions.skills.first { $0.name == name })
            let draft = browser.dotDraft
            draft.skill = skill
            draft.text = name == "browse" ? "https://example.org" : ""
            let sheet = DotSkillSheet(skill: skill, dot: dot, cloud: cloud, assistant: f.store,
                                      store: browser, notebook: .init(vault: f.vault), draft: draft)
            let view = NSHostingView(rootView: sheet.dotAppearance(dot).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 540),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(150))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: dir).appendingPathComponent("skill-\(name).png"))
        }
    }
}
