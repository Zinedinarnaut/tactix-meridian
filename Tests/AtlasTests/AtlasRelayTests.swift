import Foundation
import Network
import Testing
import WebKit
@testable import Atlas

@MainActor @Suite("Atlas Relay window", .serialized)
struct AtlasRelayTests {
    @Test func publicHTTPSOnly() throws {
        for target in ["localhost", "http://example.org", "file:///etc/hosts", "user@host.example", "127.0.0.1",
                       "https://root:pw@example.com/", "https://192.168.1.1/path", "https://example.com:8080/",
                       "https://[::1]/", "javascript:alert(1)", "https://router.home", "https://host.local/",
                       "https://info.onion", "https://example.org\nbad"] {
            #expect(RelayTarget.resolve(target) == nil)
        }
        #expect(RelayTarget.resolve("example.org/a?q=3")?.absoluteString == "https://example.org/a?q=3")
        #expect(RelayTarget.resolve("https://www.swift.org/")?.host == "www.swift.org")
        #expect(RelayTarget.resolve("swift programming")?.host == "duckduckgo.com")
    }

    @Test func acceptsOnlyPinnedKeysWithPrivatePermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["known_hosts", "identity"] {
            let path = root.appendingPathComponent(name)
            try Data("fixture".utf8).write(to: path)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        }
        let host = root.appendingPathComponent("host")
        try Data("-F invalid".utf8).write(to: host)
        #expect(throws: RelayError.self) { _ = try RelayPairing(folder: root) }
        try Data("my-pi.local".utf8).write(to: host)
        let pairing = try RelayPairing(folder: root)
        let args = try #require(pairing.process(socket: "control", master: true).arguments)
        for setting in ["StrictHostKeyChecking=yes", "BatchMode=yes", "ClearAllForwardings=yes", "IdentityAgent=none"] {
            #expect(args.contains(setting))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: root.appendingPathComponent("identity").path)
        #expect(throws: RelayError.self) { _ = try RelayPairing(folder: root) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RELAY_PROBE"] == "1"))
    func pairedExitAndLostRoute() async throws {
        let session = RelayBrowser()
        await session.connect()
        defer { session.close() }
        let view = try #require(session.browser)
        #expect(!view.configuration.websiteDataStore.isPersistent)
        #expect(view.configuration.websiteDataStore.proxyConfigurations.first?.allowFailover == false)
        session.visit("example.com")
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(100))
            if view.title == "Example Domain" || session.error != nil { break }
        }
        #expect(view.title == "Example Domain")
        #expect(session.error == nil)
        session.close()
        #expect(session.browser == nil && session.address.isEmpty)
        // A fresh, distinct data store pointing to a closed local port must
        // never fetch a different origin directly when the relay disappears.
        let unavailable = try await RelayBrowser.makeBrowser(port: 1)
        unavailable.navigationDelegate = session
        unavailable.load(URLRequest(url: try #require(URL(string: "https://example.org/"))))
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(100))
            if session.error != nil || unavailable.title != nil { break }
        }
        #expect(session.error != nil && (unavailable.title ?? "").isEmpty)
    }
}
