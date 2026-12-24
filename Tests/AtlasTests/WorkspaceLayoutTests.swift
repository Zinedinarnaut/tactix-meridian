import AppKit
import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Workspace appearance", .serialized)
struct WorkspaceLayoutTests {
    @Test func desktopSections() async throws {
        _ = NSApplication.shared
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        try await fixture.connect()
        let model = fixture.store.makeWorkspace()
        let example = try model.library.save(WorkspaceDocument(kind: .report, title: "Swift libraries for Markdown",
            body: "## Findings\n\n- Use a parser with support for **headings** and tables [1].\n- Test links in both themes.",
            tags: "research, swift", pinned: true, sources: [fixture.source]))
        try model.library.save(.init(body: "Remember to check the source of each quote.", tags: "writing"))
        try model.library.save(.init(kind: .prompt, title: "Release notes", body: "Group these changes by feature."))
        try fixture.vault.write([AssistantConversation(id: UUID(), title: "How Markdown works", messages: [
            .init(role: .user, content: "What are Markdown tables?"),
            .init(role: .assistant, content: "Make a table with a header and a row of hyphens.")
        ], updatedAt: Date(), provider: .groq)], key: "assistant-conversations")
        fixture.store.reloadConfiguration()
        var comparison = WorkspaceComparison(question: "Explain why the sky is blue in two sentences.")
        comparison.answers = [
            .init(id: "A", provider: .apple, text: "The sky appears blue because air scatters blue light more strongly than red light. That scattered light reaches your eyes from many directions.", complete: true),
            .init(id: "B", provider: .groq, text: "Gas molecules scatter shorter wavelengths more strongly. Our eyes are especially sensitive to blue among those scattered colours.", complete: true)
        ]
        model.comparison = comparison
        for scheme in [ColorScheme.light, .dark] {
            for section in WorkspaceSection.allCases {
                try check(AtlasWorkspaceView(model: model, route: .init(section: section), openLink: { _ in }, returnToChat: {}), scheme, section.rawValue)
            }
            try check(WorkspaceEditor(library: model.library, initial: example, openLink: { _ in }, didSave: { _ in }),
                      scheme, "editor", width: 600, height: 505)
        }
        model.research.question = "What is Swift?"
        model.research.scope = .broad
        model.findSources()
        try await fixture.wait { !model.busy }
        try check(AtlasWorkspaceView(model: model, route: .init(), openLink: { _ in }, returnToChat: {}), .dark, "sources")
        model.research.report = example
        model.research.reportProvider = .groq
        try check(AtlasWorkspaceView(model: model, route: .init(), openLink: { _ in }, returnToChat: {}), .light, "report")
    }

    private func check<V: View>(_ content: V, _ scheme: ColorScheme, _ name: String, width: CGFloat = 824, height: CGFloat = 576) throws {
        let framed = content.frame(width: width, height: height).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: framed)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame.size = host.fittingSize
        #expect(abs(host.bounds.width - width) < 1)
        #expect(abs(host.bounds.height - height) < 1)
        guard let destination = ProcessInfo.processInfo.environment["ATLAS_WORKSPACE_PREVIEW"] else { return }
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let file = name + (scheme == .dark ? "-dark" : "-light") + ".png"
        try data.write(to: URL(fileURLWithPath: destination).appendingPathComponent(file))
    }
}
