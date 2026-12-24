import Foundation
import Testing
@testable import Atlas

@Suite("Dot local browser connection")
struct DotBrowserLANTests {
    private func select(_ address: String, mask: UInt32 = 0xffffff00) throws -> DotBrowserLAN? {
        let data = try JSONSerialization.data(withJSONObject: ["peers": [["address": address, "base_port": 8443]]])
        return DotBrowserLAN.select(data, interfaces: [.init(address: 0xc0a82a0a, mask: mask)])
    }

    @Test func localRequiresPairedOnLinkAddress() throws {
        #expect(try select("192.168.42.150")?.address == "192.168.42.150")
        #expect(try select("192.168.42.150", mask: 0xffffff80) == nil)
        #expect(try select("192.168.42.150", mask: 0) == nil)
        for value in ["192.168.42.0", "192.168.42.255", "192.168.42.10", "192.168.43.5",
                      "127.0.0.1", "224.0.0.1", "8.8.8.8", "192.168.42.150:9443",
                      "192.168.42.150%en0", "192.168.42.150\0x", "host.local", "::1"] {
            #expect(try select(value, mask: 0xffff0000) == nil)
        }
        #expect(DotBrowserLAN.select(Data("bad".utf8), interfaces: [.init(address: 1, mask: 1)]) == nil)
    }

    @Test func retryOnlyWhileOpening() async throws {
        let candidate = try select("192.168.42.150")
        let route = try #require(candidate)
        var attempts = [Bool]()
        let value = try await DotBrowserLAN.connect(route) { local in
            attempts.append(local != nil)
            if local != nil { throw DotBrowserLAN.Unavailable() }
            return 1
        }
        #expect(value == 1)
        #expect(attempts == [true, false])
        for failure in [CTOSAccountError.unauthorized as Error, CancellationError(), DotBrowserFailure.expired] {
            attempts = []
            do {
                try await DotBrowserLAN.connect(route) { local -> Void in
                    attempts.append(local != nil)
                    throw failure
                }
                Issue.record("Expected a terminal error")
            } catch {
                #expect(attempts == [true])
            }
        }
        let direct = try await DotBrowserLAN.connect(nil) { $0 == nil }
        #expect(direct)
    }

    @Test func unavailableRelayHasBoundedWait() async {
        do {
            try await DotLANHandshake().waitForUpgrade(timeout: .milliseconds(10))
            Issue.record("Expected a timeout")
        } catch {
            #expect(error is DotBrowserLAN.Unavailable)
        }
    }
}
