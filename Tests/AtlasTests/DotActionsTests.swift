import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot conversation actions", .serialized)
struct DotActionsTests {
    @Test func everydayIntentAndStructuredOutput() throws {
        for text in ["remind me in 30 minutes", "Can you schedule a reminder for Friday?", "watch GitHub rust-lang/rust every morning", "Ping me at 10", "check every Monday", "On the Pi, remind me tomorrow", "On Dot Cloud, remind me tomorrow", "send me a daily summary"] {
            #expect(DotPlanner.isRequest(text))
        }
        for text in ["How do I schedule a meeting?", "Stop my reminder", "What is a timer?", "Hello there"] {
            #expect(!DotPlanner.isRequest(text))
        }
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let json = #"{"title":"Rust changes","time":"2027-01-05 08:00","repeatEvery":"daily","kind":"github","keywords":"rust-lang/rust"}"#
        let plan = DotPlanner.parse(json, input: "Summarize rust-lang/rust on GitHub every morning", now: now, calendar: calendar, connected: true, canSummarize: true)
        guard case .ready(let p) = plan else { Issue.record("No proposed task"); return }
        #expect(p.pi && p.cloudPlan.kind == .github && p.cloudPlan.summarize == true)
        #expect(p.options.keywords == "rust-lang/rust")
        #expect(p.cadence == .daily)
        #expect(calendar.component(.hour, from: p.date) == 8)
        let mac = DotPlanner.parse(json, input: "on my Mac", now: now, calendar: calendar, connected: true, canSummarize: true)
        guard case .ready(let local) = mac else { Issue.record("Missing Mac option"); return }
        #expect(!local.pi)
        let missing = DotPlanner.parse(nil, input: "Remind me to check the oven", now: now, connected: false, canSummarize: false)
        guard case .clarify = missing else { Issue.record("Invented time"); return }
        for bad in [json.replacingOccurrences(of: "rust-lang/rust", with: "api_key=bad"), "bad JSON", json.replacingOccurrences(of: "2027", with: "2025")] {
            let invalid = DotPlanner.parse(bad, input: "Check GitHub", now: now, connected: false, canSummarize: false)
            guard case .clarify = invalid else { Issue.record("Unexpected proposal"); return }
        }
    }

    @Test func typedConfirmationCreatesExactlyOneMacReminder() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        let draft = DotDraft()
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let start = Date()
        #expect(draft.actions.handle("Remind me in 15 minutes to stretch", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        try await f.wait { !draft.actions.busy }
        #expect(f.apple.requests.count == 1)
        #expect(f.apple.requests.first?.history.isEmpty == true)
        #expect(dot.jobs.isEmpty)
        #expect(draft.actions.proposal?.title == "stretch")
        #expect(draft.actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(!draft.actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        let job = try #require(dot.jobs.first)
        #expect(job.prompt == "stretch" && job.reminder && job.cadence == .once)
        #expect(abs(job.nextRun.timeIntervalSince(start) - 900) < 2)
        #expect(dot.jobs.count == 1)
        #expect(dot.messages.last?.content.contains("Scheduled") == true)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.jobs.first?.id == job.id)
        #expect(!draft.actions.active)
    }

    @Test func cancellationDoesNotArmOrSendTheFollowingChat() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        let draft = DotDraft()
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        #expect(draft.actions.handle("Remind me in 10 minutes to take a break", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        draft.actions.reset()
        try await Task.sleep(for: .milliseconds(80))
        #expect(dot.jobs.isEmpty && !draft.actions.active)
        #expect(draft.actions.handle("remind me to stand", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        try await f.wait { !draft.actions.busy }
        #expect(draft.actions.question != nil)
        #expect(draft.actions.handle("cancel", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(dot.jobs.isEmpty && !draft.actions.active)
        #expect(!draft.actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
    }

    @Test func pluginsAndSkillsAreScopedAndPersistWithoutModelPrivateContext() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let lib = dot.additions
        let skill = try DotSkill.markdown("---\nname: shorten\ndescription: >\n  Shorten a long answer\n---\nUse one sentence.")
        try lib.install(skill)
        #expect(throws: AssistantError.self) { try lib.install(skill) }
        #expect(throws: AssistantError.self) { try lib.install(DotSkill(name: "review", description: "Other", instructions: "Example")) }
        #expect(throws: AssistantError.self) { try DotSkill.markdown("---\nname: test\n---\nNo metadata") }
        let plugin = try DotPlugin.decode(Data(#"{"name":"Testing","description":"Help with notes","skills":[{"name":"recap","description":"Summarize","instructions":"Use bullets"}]}"#.utf8))
        try lib.install(plugin)
        #expect(lib.skills.contains(plugin.skills[0]))
        lib.toggle(plugin)
        #expect(!lib.skills.contains(plugin.skills[0]))
        #expect(dot.remember("Confidential memory"))
        #expect(dot.send("Prior message"))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("Please condense my notes", skill: skill))
        try await f.wait { !dot.isRunning }
        let request = try #require(f.apple.requests.last)
        #expect(request.prompt.contains(skill.instructions))
        #expect(!request.prompt.contains("Confidential memory"))
        #expect(request.history.isEmpty)
        #expect(dot.messages.last?.contextTitle == "/shorten")
        dot.stop()
        dot.start(assistant: f.store)
        #expect(lib.skills.contains(skill) && !lib.enabled(plugin))
        #expect(!dot.send("test", skill: plugin.skills[0]))
        lib.remove(plugin)
        #expect(!lib.plugins.contains(plugin))
    }

    @Test func mcpProposalNeedsClickAndNeverInvokesRemovedTools() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        let draft = DotDraft()
        let cloud = DotCloudStore(account: CTOSAccountStore(endpoint: nil, vault: f.vault), vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let tool = DotMCPTool(name: "test", description: "dummy", inputSchema: "{}")
        let server = DotServer(id: UUID(), name: "Example", endpoint: URL(string: "https://fixture.invalid/mcp")!, token: nil, tools: [tool])
        try dot.additions.save(server)
        draft.mcp = .init(serverID: server.id, tool: tool)
        #expect(draft.actions.handle(#"{"sample":1}"#, dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        try await f.wait { !draft.actions.busy }
        #expect(draft.actions.review?.endpoint == server.endpoint)
        #expect(f.apple.requests.isEmpty)
        #expect(draft.actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(draft.actions.review != nil && !draft.actions.busy)
        dot.additions.remove(server)
        draft.actions.runTool(dot: dot)
        try await f.wait { !draft.actions.busy }
        #expect(draft.actions.output == DotMCPError.changed.localizedDescription)
        #expect(dot.messages.isEmpty)
    }
}
