import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot Pi browser permissions", .serialized)
struct DotNetworkTests {
    @MainActor private final class Fixture {
        let workspace: WorkspaceFixture
        let account: CTOSAccountStore
        let pi = DotPiFixture()
        let cloud: DotCloudStore

        init(failClose: Bool = false) throws {
            workspace = try WorkspaceFixture()
            let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
            account = CTOSAccountStore(endpoint: endpoint, vault: workspace.vault, apiFactory: { _ in CloudAccountAPI() })
            cloud = DotCloudStore(account: account, vault: workspace.vault, browserTransport: .init(
                open: { [pi] _, _, id in try await pi.access.connect(id) },
                close: { [pi] _, _, id in
                    await pi.access.close(id)
                    if failClose { throw CTOSAccountError.invalidResponse }
                }
            )) { _, _, _ in DotCloudState(canSummarize: true) }
        }

        func start() async throws -> DotBrowserAccess {
            struct Legacy: Codable { var enabled = true; var seen = Set<UUID>() }
            await account.signIn(username: "alice", password: "fixture")
            let key = try #require(cloud.identity)
            try workspace.vault.write(Legacy(), key: key)
            cloud.start()
            try await workspace.wait { !self.cloud.busy }
            return try #require(cloud.browserAccess())
        }

        func clean() {
            cloud.stop()
            workspace.clean()
        }
    }

    @Test func revokeCancelsVisibleAndHiddenDesktopsWithoutStoppingCloudJobs() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let access = try await f.start()
        let visible = UUID(), hidden = UUID(), closed = UUID()
        _ = try await access.connect(visible)
        let inactive = try await access.connect(hidden)
        inactive.stream.cancel()
        _ = try await access.connect(closed)
        access.didClose?(closed)
        f.cloud.setBrowserNetworkAllowed(false)
        #expect(!access.current() && f.cloud.browserOwner == nil && f.cloud.browserAccess() == nil)
        #expect(f.cloud.enabled && f.cloud.canSummarize)
        await #expect(throws: CancellationError.self) { _ = try await access.connect(UUID()) }
        try await f.workspace.wait { !f.cloud.closingBrowsers && f.pi.connections.first?.socket.closed == true }
        #expect(Set(f.pi.closed) == [visible, hidden] && f.pi.closed.count == 2)
        #expect(f.cloud.browserNotice == nil)
        f.cloud.stop()
        f.cloud.start()
        try await f.workspace.wait { !f.cloud.busy }
        #expect(f.cloud.canSummarize && !f.cloud.browserNetworkAllowed)
        f.cloud.setBrowserNetworkAllowed(true)
        #expect(f.cloud.browserAccess() != nil && !access.current())
    }

    @Test func cleanupErrorLeavesAccessOffAndOldCapabilityRevoked() async throws {
        let f = try Fixture(failClose: true)
        defer { f.clean() }
        let access = try await f.start()
        _ = try await access.connect(UUID())
        f.cloud.setBrowserNetworkAllowed(false)
        try await f.workspace.wait { !f.cloud.closingBrowsers }
        #expect(!f.cloud.browserNetworkAllowed && f.cloud.browserNotice?.contains("inactivity") == true)
        f.cloud.dismissBrowserNotice()
        f.cloud.setBrowserNetworkAllowed(true)
        #expect(f.cloud.browserAccess() != nil && !access.current())
    }

    @Test func noSessionCleanupWithAnotherUsersCredentials() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let access = try await f.start()
        let id = UUID()
        _ = try await access.connect(id)
        await f.account.signOut()
        f.cloud.accountChanged()
        await f.account.signIn(username: "bob", password: "fixture")
        f.cloud.accountChanged()
        f.cloud.setEnabled(true)
        try await f.workspace.wait { !f.cloud.busy }
        await access.close(id)
        let other = try #require(f.cloud.browserAccess())
        let newID = UUID()
        _ = try await other.connect(newID)
        f.cloud.setBrowserNetworkAllowed(false)
        try await f.workspace.wait { !f.cloud.closingBrowsers }
        #expect(f.pi.closed == [newID])
    }
}
