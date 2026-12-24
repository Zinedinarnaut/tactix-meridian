import Foundation
import Testing
@testable import Atlas

@Suite("Public phone connection profiles")
struct HomeConnectionProfileTests {
    private let pin = String(repeating: "a", count: 64)

    @Test func publicRoundTripHasOnlyAddressAndCertificate() throws {
        let endpoint = try HomeEndpoint(url: URL(string: "https://192.168.0.60:8790")!, certificateSHA256: pin)
        let data = try JSONEncoder().encode(HomeConnectionProfile(endpoint: endpoint))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["version", "endpoint"])
        let identity = try #require(object["endpoint"] as? [String: Any])
        #expect(Set(identity.keys) == ["url", "certificateSHA256"])
        #expect(try HomeConnectionProfile.read(data).phoneEndpoint() == endpoint)
    }

    @Test func secretFieldsAndUnknownVersionsAreRejected() throws {
        for extra in ["ownerToken", "password", "accessToken", "refreshToken"] {
            let top: [String: Any] = ["version": 1, "endpoint": ["url": "https://home.local:8790", "certificateSHA256": pin], extra: "synthetic"]
            #expect(throws: (any Error).self) { try HomeConnectionProfile.read(JSONSerialization.data(withJSONObject: top)) }
            let nested: [String: Any] = ["version": 1, "endpoint": ["url": "https://home.local:8790", "certificateSHA256": pin, extra: "synthetic"]]
            #expect(throws: (any Error).self) { try HomeConnectionProfile.read(JSONSerialization.data(withJSONObject: nested)) }
        }
        let value: [String: Any] = ["version": 2, "endpoint": ["url": "https://home.local:8790", "certificateSHA256": pin]]
        #expect(throws: (any Error).self) { try HomeConnectionProfile.read(JSONSerialization.data(withJSONObject: value)) }
    }

    @Test func phoneCannotConnectToItsOwnLoopbackOrAnUnpinnedPublicHost() throws {
        for address in ["https://localhost:8790", "https://127.0.0.1:8790", "https://[::1]:8790"] {
            let endpoint = try HomeEndpoint(url: URL(string: address)!, certificateSHA256: pin)
            #expect(throws: HomeAccountError.invalidEndpoint) { try HomeConnectionProfile(endpoint: endpoint).phoneEndpoint() }
        }
        for address in ["http://192.168.0.60:8790", "https://example.com:8790", "https://user:pass@home.local:8790", "https://home.local:8790/?token=x"] {
            let value: [String: Any] = ["version": 1, "endpoint": ["url": address, "certificateSHA256": pin]]
            #expect(throws: (any Error).self) { try HomeConnectionProfile.read(JSONSerialization.data(withJSONObject: value)) }
        }
    }

    @Test func malformedAndOversizedFilesFailBeforeUse() throws {
        for data in [Data(), Data("{}".utf8), Data(repeating: 32, count: 16_385)] {
            #expect(throws: (any Error).self) { try HomeConnectionProfile.read(data) }
        }
    }
}
