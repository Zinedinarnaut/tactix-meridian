import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot skill Pi reader", .serialized)
struct DotSkillBrowserTests {
    private let url = URL(string: "https://example.org/article")!

    @Test func commandsNeverSendPageContentOrAcceptPrivateTargets() throws {
        let id = UUID()
        for op in [DotSkillBrowserCommand.Operation.navigate, .snapshot, .read] {
            let data = try DotSkillBrowserCommand(op: op, session: id, url: op == .navigate ? url : nil).payload()
            var expected = ["op": op.rawValue, "session": id.uuidString.lowercased()]
            if op == .navigate { expected["url"] = url.absoluteString }
            #expect(try JSONDecoder().decode([String: String].self, from: data) == expected)
        }
        for text in ["http://example.org", "https://127.0.0.1", "https://host.local", "https://host.ts.net",
                     "https://a.test", "https://user@example.org", "https://example.org/?token=123", "file:///tmp/read"] {
            let bad = try #require(URL(string: text))
            #expect(throws: DotBrowserFailure.blocked) {
                _ = try DotSkillBrowserCommand(op: .navigate, session: id, url: bad).payload()
            }
        }
        #expect(throws: DotBrowserFailure.blocked) {
            _ = try DotSkillBrowserCommand(op: .read, session: id, url: url).payload()
        }
    }

    @Test func verifiesRenderedPageWithoutFollowingSuggestions() async throws {
        let id = UUID()
        var calls = [DotSkillBrowserCommand.Operation]()
        let page = try await DotSkillBrowserPage.read(url, session: id) { command in
            #expect(command.session == id)
            calls.append(command.op)
            switch command.op {
            case .navigate: return .init(session: id, loading: true)
            case .snapshot: return .init(session: id, url: url, loading: false)
            case .read:
                return .init(session: id, url: url, title: "Reader", loading: false,
                             text: "  See https://example.com/help or https://host.ts.net/ or https://example.com/help  ")
            }
        }
        #expect(calls == [.navigate, .snapshot, .read])
        #expect(page.title == "Reader" && page.url == url && page.text.hasPrefix("See"))
        #expect(page.links.map(\.absoluteString) == ["https://example.com/help"])
    }

    @Test func rejectsPartialStaleForeignAndSensitiveResponses() async throws {
        let id = UUID()
        let invalid: [DotSkillBrowserFrame] = [
            .init(session: UUID(), url: url, loading: false, text: "Other session"),
            .init(session: id, url: url, loading: true, text: "Loading"),
            .init(session: id, url: URL(string: "https://example.org/changed"), loading: false, text: "Changed"),
            .init(session: id, url: url, loading: false, text: "  "),
            .init(session: id, url: url, loading: false, text: "token=private"),
            .init(session: id, url: url, loading: false, text: String(repeating: "a", count: 3601))
        ]
        for frame in invalid {
            await #expect(throws: (any Error).self) {
                _ = try await DotSkillBrowserPage.read(url, session: id) { command in
                    command.op == .read ? frame : .init(session: id, url: url, loading: false)
                }
            }
        }
        var commands = [DotSkillBrowserCommand.Operation]()
        await #expect(throws: AssistantError.self) {
            _ = try await DotSkillBrowserPage.read(url, session: id) { command in
                commands.append(command.op)
                return .init(session: id, url: URL(string: "https://example.com/"), loading: false)
            }
        }
        #expect(commands == [.navigate])
        commands.removeAll()
        await #expect(throws: AssistantError.self) {
            _ = try await DotSkillBrowserPage.read(url, session: id) { command in
                commands.append(command.op)
                return .init(session: id, loading: true)
            }
        }
        #expect(commands == [.navigate, .snapshot, .snapshot, .snapshot])
    }

    @Test(arguments: ["success", "takeover", "revoke", "cancel"])
    func temporaryReaderLifecycle(_ scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = EncryptedVault(directory: directory, keyStore: MemoryVaultKeyStore())
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: vault, apiFactory: { _ in CloudAccountAPI() })
        let pi = SkillReaderFixture()
        let cloud = DotCloudStore(account: account, vault: vault, browserTransport: .init(
            open: { _, _, _ in throw CTOSAccountError.forbidden },
            close: { _, _, id in await pi.close(id) },
            read: { _, _, input in try await pi.step(input, delay: scenario != "success") }
        )) { _, _, _ in DotCloudState() }
        defer { cloud.stop() }
        let tabs = DotBrowserTabs()
        await account.signIn(username: "alice", password: "fixture")
        cloud.start()
        await #expect(throws: AssistantError.self) { _ = try await tabs.readForSkill(url, cloud: cloud) }
        cloud.setEnabled(true)
        tabs.bind(cloud.browserAccess())
        tabs.takeOver()
        await #expect(throws: AssistantError.self) { _ = try await tabs.readForSkill(url, cloud: cloud) }
        #expect(await pi.operations.isEmpty)
        tabs.giveBack()
        let request = Task { try await tabs.readForSkill(url, cloud: cloud) }
        for _ in 0..<200 where await pi.operations.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        switch scenario {
        case "takeover": tabs.takeOver(); tabs.giveBack()
        case "revoke": cloud.setBrowserNetworkAllowed(false)
        case "cancel": request.cancel()
        default: break
        }
        if scenario == "success" {
            let page = try await request.value
            #expect(page.text == "Article")
            #expect(await pi.operations == [.navigate, .read])
        } else {
            await #expect(throws: CancellationError.self) { _ = try await request.value }
            #expect(await pi.operations == [.navigate])
        }
        for _ in 0..<200 where cloud.closingBrowsers { try await Task.sleep(for: .milliseconds(5)) }
        let first = try #require(await pi.session)
        #expect(await pi.closed == [first])
        #expect(tabs.items.isEmpty && !tabs.isPresented)
    }
}

private actor SkillReaderFixture {
    var operations = [DotSkillBrowserCommand.Operation]()
    var session: UUID?
    var closed = [UUID]()
    func close(_ id: UUID) { closed.append(id) }
    func step(_ command: DotSkillBrowserCommand, delay: Bool) async throws -> DotSkillBrowserFrame {
        if session == nil { session = command.session }
        #expect(session == command.session)
        operations.append(command.op)
        if delay { try await Task.sleep(for: .seconds(2)) }
        return .init(session: command.session, url: URL(string: "https://example.org/article"),
                     loading: false, text: command.op == .read ? "Article" : nil)
    }
}
