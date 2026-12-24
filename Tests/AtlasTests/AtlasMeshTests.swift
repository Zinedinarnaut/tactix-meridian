import Foundation
import Network
import Testing
@testable import Atlas

@Suite("Mesh Encrypted Network adapter")
struct AtlasMeshTests {
    @Test func disabledAndUnavailableAreDistinct() {
        let config = URLSessionConfiguration.ephemeral
        let disabled = AtlasMesh(enabled: false, folder: nil, helper: nil)
        #expect(!AtlasMesh.current.enabled)
        #expect(disabled.port(.browser) == 0)
        disabled.configure(config, for: .dot)
        #expect(config.proxyConfigurations.isEmpty)

        let unavailable = AtlasMesh(enabled: true, folder: nil, helper: nil)
        #expect(!unavailable.paired)
        #expect(unavailable.port(.browser) == 1)
        unavailable.configure(config, for: .dot)
        #expect(config.proxyConfigurations.count == 1)
        #expect(config.proxyConfigurations.first?.allowFailover == false)
    }

    @Test func rejectsStaleOrAmbiguousListeners() {
        let good = #"{"pid":55,"browser":41001,"dot":41002,"agent":41003,"services":41004}"#
        #expect(AtlasMesh.Ports.validated(Data(good.utf8), for: 55)?[.dot] == 41002)
        #expect(AtlasMesh.Ports.validated(Data(good.utf8), for: 99) == nil)
        for invalid in ["0", "1", "1023", "41002", "65536", "-1", "null"] {
            let data = Data(good.replacingOccurrences(of: "41001", with: invalid).utf8)
            #expect(AtlasMesh.Ports.validated(data, for: 55) == nil)
        }
    }

    @Test func localDestinationsNeverUseImplicitProxyExceptions() {
        for host in ["localhost", "a.localhost", "server.local", "127.0.0.1", "127.1", "[::1]", "10.0.0.1"] {
            #expect(!AtlasMesh.accepts(URL(string: "https://\(host)/")))
        }
        #expect(AtlasMesh.accepts(URL(string: "https://example.com/")))
        #expect(AtlasMesh.accepts(URL(string: "wss://example.ts.net/")))
    }

    @Test func helperLifecycle() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let client = folder.appending(path: "client")
        for path in [folder, client] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("{}".utf8).write(to: client.appending(path: "routes.json"))
        let helper = folder.appending(path: "fixture")
        try Data("""
        #!/bin/sh
        umask 077
        printf '{"pid":%s,"browser":41001,"dot":41002,"agent":41003,"services":41004}' "$$" > "$5"
        read -r line
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let mesh = AtlasMesh(enabled: true, folder: folder, helper: helper)
        #expect(mesh.paired)
        #expect(mesh.available)
        #expect(mesh.port(.browser) == 41001)
        #expect(mesh.port(.dot) == 41002)
        #expect(mesh.port(.agent) == 41003)
        #expect(mesh.port(.services) == 41004)
        mesh.stop()
        for _ in 0..<100 where mesh.available { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!mesh.available)
        #expect(mesh.port(.dot) == 1)
    }
}
