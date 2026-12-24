import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot response rendering")
struct DotReplyTests {
    private let answer = """
        ## A quieter morning

        Start with **one small change**. Save the rest for later.

        1. Pick a task from `Inbox`.
        2. Set a timer and mute notifications.

        > A short break counts, too.

        | Activity | Time |
        | :--- | ---: |
        | Focus | **25 min** |
        | Walk | 5 min |

        ```swift
        let duration = Duration.seconds(25 * 60)
        ```
        """

    @Test func preparedReplyPreservesFormattingAndLiteralCode() async throws {
        let prepared = try await PreparedMarkdown.prepare(.init(text: answer, citations: []))
        #expect(prepared.blocks == MarkdownDocument(answer).blocks)
        #expect(prepared.blocks.count == 6)
        for source in ["A quieter morning", "Pick a task from `Inbox`.", "A short break counts, too.", "Time", "**25 min**"] {
            #expect(prepared.inline(source, citations: []) == MarkdownInline.attributed(source))
        }
        #expect(prepared.inline("let duration = Duration.seconds(25 * 60)", citations: []) == nil)
    }

    @Test func citationsCannotLeakBetweenRepliesOrBeOverridden() async throws {
        let source = "Read [1] or [fake](https://example.org/other) or [file](file:///tmp/test)."
        let links: [URL?] = [URL(string: "https://example.org/report")]
        let prepared = try await PreparedMarkdown.prepare(.init(text: source, citations: links))
        let spans = try #require(prepared.inline(source, citations: links))
        #expect(spans.runs.compactMap(\.link) == links.compactMap { $0 })
        #expect(prepared.inline(source, citations: []) == nil)
        #expect(prepared.inline(source, citations: [URL(string: "https://example.org/other")]) == nil)
    }

    @Test func clusteredCitationsAreSeparateLinksInReadingOrder() async throws {
        let source = "Trending 🌏 **projects**[3][4][5]. More 【2, 3】, missing [9] and literal `a[1]`."
        let urls = (1...5).map { URL(string: "https://github.com/atlas/project-\($0)") }
        let prepared = try await PreparedMarkdown.prepare(.init(text: source, citations: urls, research: true), forDot: true)
        let spans = try #require(prepared.inline(source, citations: urls))
        #expect(prepared.citedNumbers == [3, 4, 5, 2])
        #expect(spans.runs.compactMap { $0[DotInlineCitations.Number.self] } == [3, 4, 5, 2, 3])
        for run in spans.runs where run[DotInlineCitations.Number.self] != nil {
            #expect(spans[run.range].characters.count == 1)
        }
        #expect(spans.runs.compactMap(\.link) == [3, 4, 5, 2, 3].compactMap { urls[$0 - 1] })
        #expect(spans.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(String(spans.characters).contains("[9]"))
        #expect(String(spans.characters).contains("a[1]"))
        #expect(!String(spans.characters).contains("[3][4][5]"))
        #expect(prepared.input.text == source)
    }

    @Test func citationGapsAndUntrustedDestinationsNeverCreateActions() async throws {
        let source = "Unverified [1][2][3][0] [invented](https://example.com/bogus)."
        let links: [URL?] = [nil, URL(string: "https://localhost/private"), URL(string: "https://example.org/good")]
        let prepared = try await PreparedMarkdown.prepare(.init(text: source, citations: links, research: true), forDot: true)
        let spans = try #require(prepared.inline(source, citations: links))
        #expect(prepared.citedNumbers == [3])
        #expect(spans.runs.compactMap(\.link) == links.suffix(1).compactMap { $0 })
        let empty = try await PreparedMarkdown.prepare(.init(text: source, citations: [], research: true), forDot: true)
        #expect(empty.inline(source, citations: [])?.runs.compactMap(\.link).isEmpty == true)
        let plain = try await PreparedMarkdown.prepare(.init(text: source, citations: []), forDot: true)
        #expect(plain.inline(source, citations: [])?.runs.compactMap(\.link).count == 1)
    }

    @Test func formattingHintFitsModelBudgetAndSkipsVoiceCalls() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        try await fixture.connect()
        var request = DotRequest(prompt: "Compare two options", name: "Dot", provider: .groq, responseMode: .deep)
        _ = try await DotRunner.run(request, assistant: fixture.store) { _ in }
        let sent = try #require(fixture.groq.requests.last)
        #expect(sent.prompt.contains("Markdown headings"))
        #expect(sent.prompt.hasSuffix(request.prompt))

        request.voice = true
        _ = try await DotRunner.run(request, assistant: fixture.store) { _ in }
        let spoken = try #require(fixture.groq.requests.last)
        #expect(spoken.prompt.contains("Avoid Markdown"))
        #expect(!spoken.prompt.contains("Markdown headings"))

        request.voice = false
        let limit = min(GroqAssistantClient.maxPromptBytes, 6_950 - ReasoningEffort.high.responseTokens)
        request.prompt = String(repeating: "a word ", count: (limit - 210) / 7) + "end"
        _ = try await DotRunner.run(request, assistant: fixture.store) { _ in }
        let long = try #require(fixture.groq.requests.last)
        #expect(long.prompt.utf8.count <= limit)
        #expect(!long.prompt.contains("Markdown headings"))
        #expect(long.prompt.hasSuffix(request.prompt))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderFormattedReply() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let dot = DotStore(vault: fixture.vault)
        let draft = DotDraft()
        let notebook = AtlasNotebookStore(vault: fixture.vault)
        let content = VStack(spacing: 14) {
            DotMessageBubble(message: .init(role: .user, content: "How should I plan my morning?"),
                             dot: dot, draft: draft, notebook: notebook, width: 560)
            DotMessageBubble(message: .init(role: .assistant, content: answer),
                             dot: dot, draft: draft, notebook: notebook, width: 560)
        }
        .foregroundStyle(.white).frame(width: 560).padding(24)
        .background(DotStyle.canvas).environment(\.colorScheme, .dark)
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 608, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(280))
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .png, properties: [:]))
        try image.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dot-reply.png"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderResearchReply() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let fixture = try WorkspaceFixture()
        defer { fixture.clean() }
        let dot = DotStore(vault: fixture.vault)
        let receipt = ResearchReceipt(tool: .web, sources: [
            .init(title: "GitHub Trending", url: URL(string: "https://github.com/trending")!),
            .init(title: "Trending developers", url: URL(string: "https://github.com/trending/developers")!),
            .init(title: "Rust language compiler", url: URL(string: "https://github.com/rust-lang/rust")!),
            .init(title: "Swift programming language", url: URL(string: "https://github.com/swiftlang/swift")!),
            .init(title: "The Rust Programming Language", url: URL(string: "https://doc.rust-lang.org/book/")!)
        ], swarm: false)
        let message = AssistantMessage(role: .assistant, content: """
            ## Two repositories worth exploring

            The **Rust** and **Swift** compiler projects both publish their source on GitHub. Start with their contributor guides and the Rust book [3][4][5].

            - **Rust** includes its compiler and standard library [3].
            - **Swift** includes the compiler, tools and documentation [4].
            """, research: receipt)
        for width in [CGFloat(320), 820] {
            let content = DotMessageBubble(message: message, dot: dot, draft: DotDraft(),
                                           notebook: AtlasNotebookStore(vault: fixture.vault), width: width)
                .frame(width: width).padding(16).background(DotStyle.canvas).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width + 32, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(280))
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            #expect(host.fittingSize.width == width + 32)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dot-research-\(Int(width)).png"))
        }
    }
}
