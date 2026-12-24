import Foundation

/// Public Home identity only. No owner token, password or session can be exported.
struct HomeConnectionProfile: Codable, Equatable, Sendable {
    let version: Int
    let endpoint: HomeEndpoint
    init(endpoint: HomeEndpoint) { version = 1; self.endpoint = endpoint }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard Set(container.allKeys.map(\.stringValue)) == ["version", "endpoint"],
              try container.decode(Int.self, forKey: Key("version")) == 1 else { throw HomeAccountError.invalidEndpoint }
        let identity = try container.nestedContainer(keyedBy: Key.self, forKey: Key("endpoint"))
        guard Set(identity.allKeys.map(\.stringValue)) == ["url", "certificateSHA256"] else { throw HomeAccountError.invalidEndpoint }
        endpoint = try HomeEndpoint(url: identity.decode(URL.self, forKey: Key("url")),
                                    certificateSHA256: identity.decode(String.self, forKey: Key("certificateSHA256")))
        version = 1
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(version, forKey: Key("version"))
        try container.encode(endpoint, forKey: Key("endpoint"))
    }
    func phoneEndpoint() throws -> HomeEndpoint {
        let host = endpoint.url.host?.lowercased() ?? ""
        guard host != "localhost", !host.hasSuffix(".localhost"), !host.hasPrefix("127."),
              !["::1", "[::1]"].contains(host) else { throw HomeAccountError.invalidEndpoint }
        return endpoint
    }
    static func read(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 16_384 else { throw HomeAccountError.invalidEndpoint }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
