import CryptoKit
import Foundation
import Security

protocol HomeEndpointDiscovering: Sendable { func candidates() async throws -> [HomeEndpoint] }

struct LocalHomeDiscovery: HomeEndpointDiscovering {
    let certificateURL: URL
    init(certificateURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ctOS Gate/certificate.pem")) {
        self.certificateURL = certificateURL
    }
    func candidates() async throws -> [HomeEndpoint] {
        let url = certificateURL
        return try await Task.detached(priority: .utility) { try Self.readPublicCertificate(at: url) }.value
    }

    static func readPublicCertificate(at url: URL) throws -> [HomeEndpoint] {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let size = values?.fileSize, (1...65_536).contains(size) else { throw HomeAccountError.notInstalled }
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        let der: Data
        if text.contains("-----BEGIN CERTIFICATE-----") {
            guard let begin = text.range(of: "-----BEGIN CERTIFICATE-----"), let end = text.range(of: "-----END CERTIFICATE-----"),
                  begin.upperBound < end.lowerBound,
                  let decoded = Data(base64Encoded: String(text[begin.upperBound..<end.lowerBound]), options: .ignoreUnknownCharacters) else { throw HomeAccountError.invalidCertificate }
            der = decoded
        } else { der = data }
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let properties = SecCertificateCopyValues(certificate, [kSecOIDSubjectAltName] as CFArray, nil) as? [String: Any],
              let alternativeNames = properties[kSecOIDSubjectAltName as String] as? [String: Any],
              let entries = alternativeNames[kSecPropertyKeyValue as String] as? [[String: Any]] else { throw HomeAccountError.invalidCertificate }
        let hosts = entries.compactMap { $0[kSecPropertyKeyValue as String] as? String }.map { $0.lowercased() }
            .filter(HomeEndpoint.isLocalHost)
        let unique = Set(hosts)
        let ordered = unique.sorted { a, b in
            func score(_ value: String) -> Int { ["localhost", "127.0.0.1", "::1"].contains(value) ? 0 : value.hasSuffix(".local") ? 1 : 2 }
            return score(a) == score(b) ? a < b : score(a) < score(b)
        }
        let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        let endpoints = try ordered.map { host in
            let host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            guard let url = URL(string: "https://\(host):8790") else { throw HomeAccountError.invalidEndpoint }
            return try HomeEndpoint(url: url, certificateSHA256: digest)
        }
        guard !endpoints.isEmpty else { throw HomeAccountError.invalidCertificate }
        return endpoints
    }
}
