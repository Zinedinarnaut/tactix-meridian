import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot reviewed skill runs")
struct DotSkillEngineTests {
    @MainActor private final class Gate { var allowed = true }

    private func skill(_ name: String) throws -> DotSkill {
        try #require(DotPlugin.bundled.flatMap(\.skills).first { $0.name == name })
    }

    private func review(_ name: String, _ sources: [DotSkillSource], question: String = "Compare",
                        provider: AssistantProvider = .apple, credential: UUID? = nil,
                        effort: ReasoningEffort = .medium) throws -> DotSkillRun {
        try DotSkillRun(skill: skill(name), question: question, sources: sources,
                        provider: provider, credential: credential, effort: effort)
    }

    @Test func distributesUTF8BudgetAcrossSourcesAndRetainsTheQuestion() throws {
        let note = DotSkillSource(.note, label: "Short", text: "Include all of this short note.")
        let file = DotSkillSource(.file, label: "Large", text: String(repeating: "🦋", count: 12_000))
        #expect(file.text.utf8.count == 32_768)
        for provider in [AssistantProvider.apple, .groq] {
            for effort in ReasoningEffort.allCases {
                let limit = provider == .apple ? 1_700 : min(GroqAssistantClient.maxPromptBytes, 6_950 - effort.responseTokens)
                for sources in [[file, note], [note, file]] {
                    let run = try review("research", sources, provider: provider, credential: UUID(), effort: effort)
                    #expect(run.trimmed)
                    #expect((limit - 3...limit).contains(run.prompt.utf8.count))
                    #expect(run.prompt.contains(note.text) && run.prompt.contains("🦋"))
                    #expect(!run.prompt.contains("\u{FFFD}"))
                    #expect(run.prompt.hasSuffix("Compare"))
                }
            }
        }
        let short = try review("notebook", [note])
        #expect(!short.trimmed && short.receipt == nil)
        #expect(throws: AssistantError.self) { _ = try review("research", [note], question: String(repeating: "a", count: 1_700)) }
        #expect(throws: AssistantError.self) { _ = try review("research", Array(repeating: note, count: 7)) }
    }

    @Test func rejectsInvalidSourcesAndRequiresTheRightKindOfEvidence() throws {
        let note = DotSkillSource(.note, label: "Memo", text: "Evidence")
        for name in ["research", "github-ci", "browse", "transcribe"] {
            #expect(throws: AssistantError.self) { _ = try review(name, []) }
        }
        for name in ["browse", "transcribe"] {
            #expect(throws: AssistantError.self) { _ = try review(name, [note]) }
        }
        _ = try review("browse", [.init(.pi, label: "Example", text: "Visible text")])
        _ = try review("transcribe", [.init(.audio, label: "Audio", text: "Transcript")])
        _ = try review("github-ci", [.init(.file, label: "Job", text: "Build failed")])
        let invalid = [
            DotSkillSource(.note, label: "Empty", text: " \n"),
            DotSkillSource(.mcp, label: "Output", text: "password=example"),
            DotSkillSource(.tab, label: "token=example", text: "Body"),
            DotSkillSource(.web, label: "Reference", text: "Body",
                           citation: .init(title: "Local", url: URL(string: "file:///private")!))
        ]
        for source in invalid {
            #expect(throws: AssistantError.self) { _ = try review("research", [source]) }
        }
        #expect(throws: AssistantError.self) { _ = try review("research", [note], question: "api_key=example") }
    }

    @Test func bindsReviewedTextToProviderCredentialCommandAndSourcePermissions() throws {
        let gate = Gate(), id = UUID()
        let source = DotSkillSource(.mcp, label: "Tool", text: "Reviewed output", checkAccess: { gate.allowed })
        let run = try review("research", [source], provider: .groq, credential: id)
        let selected = run.skill
        try run.validate(skill: selected, question: "Compare", provider: .groq, keyID: id)
        #expect(throws: AssistantError.self) { try run.validate(skill: selected, question: "Changed", provider: .groq, keyID: id) }
        #expect(throws: AssistantError.self) { try run.validate(skill: selected, question: "Compare", provider: .groq, keyID: UUID()) }
        #expect(throws: AssistantError.self) { try run.validate(skill: selected, question: "Compare", provider: .apple, keyID: nil) }
        let other = try skill("notebook")
        #expect(throws: AssistantError.self) { try run.validate(skill: other, question: "Compare", provider: .groq, keyID: id) }
        gate.allowed = false
        #expect(throws: AssistantError.self) { try run.validate(skill: selected, question: "Compare", provider: .groq, keyID: id) }
        #expect(throws: AssistantError.self) { _ = try review("research", [source]) }
    }

    @Test func storeRechecksOnDispatchAndRefusesUnreviewedOrMixedRuns() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        let gate = Gate()
        let source = DotSkillSource(.pi, label: "Pi", text: "A page", checkAccess: { gate.allowed })
        let run = try review("browse", [source])
        #expect(!dot.send(run.question, skill: run.skill))
        #expect(!dot.send(run.question, skillRun: run))
        #expect(!dot.send(run.question, skill: run.skill, skillRun: run, voice: true))
        #expect(!dot.send(run.question, options: .init(tool: .web), skill: run.skill, skillRun: run))
        #expect(dot.send(run.question, skill: run.skill, skillRun: run))
        gate.allowed = false
        try await f.wait { !dot.isRunning }
        #expect(dot.error != nil && dot.messages.isEmpty)
        gate.allowed = true
        #expect(dot.send(run.question, skill: run.skill, skillRun: run))
        dot.additions.toggle(.connected)
        try await f.wait { !dot.isRunning }
        #expect(!dot.send(run.question, skill: run.skill, skillRun: run))
        #expect(dot.messages.isEmpty && f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func runnerRequiresReviewEvenWhenCalledOutsideTheComposer() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let run = try review("browse", [.init(.pi, label: "Pi", text: "Page body")])
        var request = DotRequest(prompt: run.question, name: "Dot", provider: .apple, skill: run.skill)
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        request.skillRun = run
        request.scheduled = true
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        request.scheduled = false
        request.prompt = "Changed"
        await #expect(throws: AssistantError.self) { _ = try await DotRunner.run(request, assistant: f.store) { _ in } }
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
    }

    @Test func evidenceOnlyReachesReviewedTurnAndPublicCitationsSurviveReload() async throws {
        let f = try WorkspaceFixture()
        try await f.connect()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        #expect(dot.remember("Compare memory-canary"))
        #expect(dot.send("prior-chat-canary"))
        try await f.wait { !dot.isRunning }
        let sources = [
            DotSkillSource(.file, label: "File", text: "file-canary"),
            DotSkillSource(.note, label: "Note", text: "note-canary"),
            DotSkillSource(.web, label: "First", text: "web-canary", citation: f.source),
            DotSkillSource(.pi, label: "Second", text: "pi-canary", citation: f.source),
            DotSkillSource(.mcp, label: "Lookup", text: "tool-canary")
        ]
        let run = try review("research", sources, provider: .groq, credential: f.store.groqCredentialID,
                             effort: f.store.configuration.reasoningEffort)
        #expect(dot.send(run.question, skill: run.skill, skillRun: run))
        try await f.wait { !dot.isRunning }
        let sent = try #require(f.groq.requests.last)
        #expect(sent.prompt == run.prompt)
        #expect(sent.history.isEmpty && sent.memories.isEmpty && sent.context == nil && !sent.agent)
        #expect(!sent.prompt.contains("memory-canary") && !sent.prompt.contains("prior-chat-canary"))
        #expect(sent.prompt.contains("[1] Search") && sent.prompt.contains("[1] Cloud browser"))
        #expect(dot.messages.last?.research?.sources == [f.source])
        #expect(dot.messages.filter { $0.role == .user }.map(\.content) == ["prior-chat-canary", run.question])
        #expect(dot.send("Next question"))
        try await f.wait { !dot.isRunning }
        let next = try #require(f.groq.requests.last)
        #expect(next.history.isEmpty && next.context == nil)
        #expect(f.groq.requests.count == 3 && f.apple.requests.isEmpty)
        #expect(await f.search.requests.isEmpty)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.count == 6 && dot.messages[3].research?.sources == [f.source])
        for source in sources {
            #expect(sent.prompt.contains(source.text))
            #expect(!next.prompt.contains(source.text))
            #expect(!dot.messages.contains { $0.content.contains(source.text) })
        }
    }

    @Test func catalogPreservesExistingUserCommandsAndOnlyRecognisesExactBuiltins() throws {
        let bundled = DotPlugin.bundled.flatMap(\.skills)
        let names = Set(bundled.map(\.name))
        #expect(names.count == bundled.count)
        #expect(names.isSuperset(of: ["compare-sources", "capture", "plan", "goal", "diagnose", "benchmark", "prep",
                                      "browse", "research", "notebook", "meeting-prep", "github-ci", "pdf", "transcribe"]))
        for plugin in DotPlugin.bundled {
            let decoded = try DotPlugin.decode(JSONEncoder().encode(plugin))
            #expect(decoded == plugin)
        }
        let custom = DotSkill(name: "browse", description: "Existing command", instructions: "Summarise pasted notes.")
        #expect(!custom.connectedSkill)
        struct EarlierLibrary: Encodable {
            let standalone: [DotSkill]
            let imported: [DotPlugin]
            let disabled: Set<String> = []
            let servers: [DotServer] = []
        }
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let plugin = DotPlugin(name: "User pack", description: "Existing skills",
                               skills: [.init(name: "plan", description: "Old", instructions: "Prioritise.")])
        try f.vault.write(EarlierLibrary(standalone: [custom], imported: [plugin]), key: "dot-addons")
        let library = DotAddons(vault: f.vault)
        library.load()
        #expect(library.ready && library.imported(plugin))
        #expect(library.skills.filter { $0.name == "browse" } == [custom])
        #expect(library.skills.filter { $0.name == "plan" } == plugin.skills)
        library.remove(custom)
        #expect(library.skills.first { $0.name == "browse" }?.connectedSkill == true)
    }
}
