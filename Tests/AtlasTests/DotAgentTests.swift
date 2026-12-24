import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot autonomous terminal", .serialized)
struct DotAgentTests {
    @Test func explicitRequestsOnlyAndBoundedPayload() throws {
        #expect(DotAgentCommand.prompt("Use /agent for this") == nil)
        #expect(DotAgentCommand.prompt("/agentx hi") == nil)
        #expect(DotAgentCommand.prompt(" /AgEnt\n compute a result  ") == "compute a result")
        #expect(DotAgentCommand.prompt("/agent") == "")
        let text = String(repeating: "⭐", count: 1000)
        let payload = try #require(try DotAgentCommand.start(text).payload())
        #expect(try JSONDecoder().decode([String:String].self, from: payload) == ["task": text])
        for invalid in ["", " ", text + "a", "secret=private", "ctos_r_abcdefghijklmnop", "x\u{202e}y", "x\u{0}y"] {
            #expect(throws: CTOSAccountError.self) { _ = try DotAgentCommand.start(invalid).payload() }
        }
        let id = UUID()
        #expect(DotAgentCommand.start("compute").path == "v1/browser/dot/agent")
        #expect(DotAgentCommand.cancel(id).method == "DELETE")
        #expect(DotAgentCommand.status(id).path == "v1/browser/dot/agent/\(id.uuidString.lowercased())")
        #expect(try DotAgentCommand.status(id).payload() == nil)
        #expect(try DotAgentCommand.cancel(id).payload() == nil)
        let valid = try JSONEncoder().encode(["id": id.uuidString, "status":"queued"])
        #expect(try DotAgentCommand.start("compute").decode(valid).message == nil)
        #expect(throws: CTOSAccountError.self) { _ = try DotAgentCommand.status(UUID()).decode(valid) }
        let oversize = try JSONEncoder().encode(["id": id.uuidString, "status":"succeeded", "output":String(repeating:"a",count:12001)])
        #expect(throws: CTOSAccountError.self) { _ = try DotAgentCommand.status(id).decode(oversize) }
    }

    @Test func waitsForStatusAndNeverReplaysARequest() async {
        let id = UUID()
        var log: [DotAgentCommand] = []
        var progress: [String] = []
        let answer = await DotAgentRunner.run(prompt: "compute", send: { command in
            log.append(command)
            switch log.count {
            case 1: return .init(id: id, status: .queued)
            case 2: return .init(id: id, status: .running)
            default: return .init(id: id, status: .succeeded, output: "42")
            }
        }, progress: { progress.append($0) }, wait: {})
        #expect(answer == "42")
        #expect(log == [.start("compute"), .status(id), .status(id)])
        #expect(progress.count == 2 && progress.first != progress.last)
        log.removeAll()
        let failed = await DotAgentRunner.run(prompt: "compute", send: {
            log.append($0)
            throw CTOSAccountError.offline
        }, progress: { _ in }, wait: {})
        #expect(failed.contains("couldn’t confirm"))
        #expect(log == [.start("compute")])
    }

    @Test func stopDuringSubmissionWaitsForTheAcceptedID() async throws {
        let id = UUID()
        var log: [DotAgentCommand] = []
        var accepted: CheckedContinuation<DotAgentResult, Never>?
        let run = Task {
            await DotAgentRunner.run(prompt: "compute", send: { command in
                log.append(command)
                try Task.checkCancellation()
                if case .start = command {
                    return await withCheckedContinuation { accepted = $0 }
                }
                return .init(id: id, status: .cancelled)
            }, progress: { _ in }, wait: {})
        }
        for _ in 0..<200 where accepted == nil { try await Task.sleep(for: .milliseconds(2)) }
        let reply = try #require(accepted)
        run.cancel()
        reply.resume(returning: .init(id: id, status: .queued))
        #expect(await run.value.contains("cancelled"))
        #expect(log == [.start("compute"), .cancel(id)])
    }

    @Test func lostStatusRequestsCleanupAndNeverClaimsAnUnconfirmedStop() async {
        let id = UUID()
        var commands = [DotAgentCommand]()
        let answer = await DotAgentRunner.run(prompt: "compute", send: { command in
            commands.append(command)
            if case .start = command { return .init(id: id, status: .running) }
            throw CTOSAccountError.offline
        }, progress: { _ in }, wait: {})
        #expect(commands == [.start("compute"), .status(id), .cancel(id)])
        #expect(answer.contains("couldn’t verify"))
    }

    @Test func reviewRequiresClickAndCloudOwnerAndNeverBecomesHistory() async throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        let draft = DotDraft()
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: f.vault, apiFactory: { _ in CloudAccountAPI() })
        let service = AgentService()
        let cloud = DotCloudStore(account: account, vault: f.vault, agentTransport: .init(send: { _, _, command in
            try await service.send(command)
        }), exchange: { _, _, _ in DotCloudState() })
        dot.start(assistant: f.store)
        defer { draft.actions.reset(); cloud.stop(); dot.stop(); f.clean() }
        await account.signIn(username: "alice", password: "fixture")
        cloud.start()
        let actions = draft.actions
        draft.text = "/agent compute"
        actions.prepareAgent("compute", cloud: cloud, draft: draft, isPrivate: false)
        #expect(!actions.active && draft.text == "/agent compute")
        draft.route = nil
        cloud.setEnabled(true)
        try await f.wait { cloud.isConnected }
        actions.prepareAgent("compute", cloud: cloud, draft: draft, isPrivate: true)
        #expect(!actions.active)
        draft.fromCloud = true
        actions.prepareAgent("compute", cloud: cloud, draft: draft, isPrivate: false)
        #expect(!actions.active)
        draft.fromCloud = false
        actions.prepareAgent("compute", cloud: cloud, draft: draft, isPrivate: false)
        #expect(actions.agentPrompt == "compute" && draft.text.isEmpty)
        #expect(actions.handle("yes", dot: dot, cloud: cloud, assistant: f.store, draft: draft))
        #expect(await service.log.isEmpty)
        actions.runAgent(dot: dot, cloud: cloud)
        actions.runAgent(dot: dot, cloud: cloud)
        try await f.wait { !actions.busy }
        #expect(actions.output == "42")
        #expect(await service.log == [.start("compute")])
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty && dot.messages.isEmpty)
        actions.reset()
        let owner = try #require(cloud.agentOwner)
        await #expect(throws: CTOSAccountError.forbidden) {
            _ = try await cloud.agentRequest(.start("unauthorized"), owner: owner)
        }
        #expect(await service.log.count == 2)
        #expect(account.isAuthenticated)
        cloud.setEnabled(false)
        await #expect(throws: CancellationError.self) {
            _ = try await cloud.agentRequest(.status(UUID()), owner: owner)
        }
        let id = UUID()
        _ = try await cloud.agentRequest(.cancel(id), owner: owner)
        #expect(await service.log.last == .cancel(id))
        cloud.setEnabled(true)
        try await f.wait { cloud.isConnected }
        actions.prepareAgent("compute", cloud: cloud, draft: draft, isPrivate: false)
        let current = try #require(cloud.agentOwner)
        await account.signOut()
        actions.runAgent(dot: dot, cloud: cloud)
        #expect(!actions.busy)
        await #expect(throws: CancellationError.self) {
            _ = try await cloud.agentRequest(.cancel(id), owner: current)
        }
        #expect(await service.log.count == 3)
    }
}

private actor AgentService {
    var log = [DotAgentCommand]()
    func send(_ command: DotAgentCommand) throws -> DotAgentResult {
        log.append(command)
        if command == .start("unauthorized") { throw CTOSAccountError.unauthorized }
        if case .cancel(let id) = command { return .init(id: id, status: .cancelled) }
        return .init(id: UUID(), status: .succeeded, output: "42")
    }
}
