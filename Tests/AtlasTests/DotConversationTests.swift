import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot conversation behavior")
struct DotConversationTests {
    @Test func repeatAndMixedReactionsAreQuiet() {
        #expect(DotReaction.automatic(for: "I just passed my exam!") == .celebrate)
        #expect(DotReaction.automatic(for: "I got the job!", proposed: .laugh) == .celebrate)
        #expect(DotReaction.automatic(for: "I'm having a rough day", proposed: .laugh) == .support)
        #expect(DotReaction.automatic(for: "I love this!") == .love)
        #expect(DotReaction.automatic(for: "Thank you!") == .like)
        #expect(DotReaction.automatic(for: "thanks bro") == .like)
        #expect(DotReaction.automatic(for: "I got accepted!") == .celebrate)
        #expect(DotReaction.automatic(for: "Thanks", previous: .like) == nil)
        #expect(DotReaction.automatic(for: "lmao 😂") == .laugh)
        #expect(DotReaction.automatic(for: "Holy moly!") == .wow)
        #expect(DotReaction.automatic(for: "Feeling proud of myself!", proposed: .celebrate) == .celebrate)
        for text in ["Write a joke", "I failed my exam lol", "I passed my test but lost my job",
                     "My friend passed away", "I love this, can you fix it?", "Search for great job",
                     "Thanks\nlet x = 0", "Neutral statement", "Please respond with a heart",
                     "I love this password", "React to this with wow", "I didn't get the job"] {
            #expect(DotReaction.automatic(for: text, proposed: .celebrate) == nil)
        }
    }

    @Test func personalityKeepsNamePreferencesAndSingleModelCall() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        try f.store.saveReplySettings(.init(instructions: "Use Australian English"), for: .groq, replacing: .init())
        let request = DotRequest(prompt: "I just got the job!", name: "Nova", provider: .groq)
        let response = try await DotRunner.run(request, assistant: f.store) { _ in }
        #expect(response.reaction == .celebrate)
        #expect(f.groq.requests.count == 1)
        let sent = try #require(f.groq.requests.first)
        #expect(sent.prompt.contains("You are Nova"))
        #expect(sent.prompt.contains(DotPersonality.guidance))
        #expect(sent.prompt.contains("Use Australian English"))
        #expect(sent.prompt.hasSuffix(request.prompt))
        #expect(await f.search.requests.isEmpty)
    }

    @Test func optOutOverridesBothMarkerAndLocalCue() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let model = WorkspaceTestModel("[[celebrate]]\nCongratulations!", f.overlap)
        let assistant = AssistantStore(defaults: f.defaults, vault: f.vault, appleClient: model,
                                       groqClient: f.groq, searchClient: f.search)
        try assistant.saveReplySettings(.init(instructions: "No reactions or emojis please."), for: .apple, replacing: .init())
        let request = DotRequest(prompt: "I passed my test!", name: "Nova", provider: .apple)
        let response = try await DotRunner.run(request, assistant: assistant) { _ in }
        #expect(response.text == "Congratulations!")
        #expect(response.reaction == nil)
        #expect(model.requests.count == 1)
        #expect(model.requests.first?.prompt.contains(DotReaction.hint) == false)
    }

    @Test func automaticReactionAppearsOnceAfterSuccessfulCompletion() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop() }
        #expect(dot.send("Thank you!"))
        let first = try #require(dot.messages.first?.id)
        #expect(dot.receipt(for: first)?.reaction == nil)
        try await f.wait { !dot.isRunning }
        #expect(dot.receipt(for: first)?.reaction == .like)
        #expect(dot.send("Thanks!"))
        try await f.wait { !dot.isRunning }
        let second = try #require(dot.messages.last(where: { $0.role == .user })?.id)
        #expect(second != first)
        #expect(dot.receipt(for: second)?.reaction == nil)
        #expect(dot.receipt(for: first)?.reaction == .like)
        #expect(f.apple.requests.count == 2)
    }

    @Test func streamingLayoutFollowsUntilReaderScrollsUp() {
        let tracker = DotScrollTracker()
        func frame(_ height: Int, _ offset: Int, width: Int = 500) -> DotScrollSample {
            .init(height: height, width: width, viewport: 400, offset: offset)
        }
        #expect(tracker.observe(frame(800, 400), following: true) == .align)
        #expect(tracker.observe(frame(800, 400), following: true) == .none)
        #expect(tracker.observe(frame(830, 400), following: true) == .align)
        #expect(tracker.observe(frame(830, 430), following: true) == .none)
        #expect(tracker.observe(frame(830, 370), following: true) == .pause)
        #expect(tracker.observe(frame(900, 370), following: false) == .none)
        #expect(tracker.observe(frame(960, 370, width: 420), following: false) == .none)
        #expect(tracker.observe(frame(960, 559, width: 420), following: false) == .resume)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func offscreenConversationHandlesMotionAndArchive() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop() }
        let draft = DotDraft()
        let notebook = AtlasNotebookStore(vault: f.vault)
        let root = DotTranscript(dot: dot, cloud: cloud, draft: draft, notebook: notebook, assistant: f.store, width: 430)
            .frame(width: 470, height: 440)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 440),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for n in 1...6 { dot.receipt("Example \(n)", "A short paragraph\n\nA second paragraph.") }
        view.layoutSubtreeIfNeeded()
        #expect(dot.send("I passed my exam!"))
        try await f.wait { !dot.isRunning }
        draft.target = dot.archivedMessages.first?.id
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        #expect(draft.target == nil)
        #expect(dot.archivedMessages.last?.content.isEmpty == false)
        #expect(view.frame.size.width == 470)
    }
}
