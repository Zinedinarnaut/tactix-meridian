import CryptoKit
import Foundation
import Security

protocol HomeAccountAPI: Sendable {
    func checkHealth() async throws
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse
    func register(inviteToken: String, username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse
    func me(accessToken: String) async throws -> HomeSessionInfo
    func refresh(refreshToken: String) async throws -> HomeAuthResponse
    func logout(refreshToken: String) async throws
}

enum HomeAuthRoute: String, Sendable {
    case health = "/health"
    case login = "/v1/browser/auth/login"
    case register = "/v1/browser/auth/register"
    case me = "/v1/browser/auth/me"
    case refresh = "/v1/browser/auth/refresh"
    case logout = "/v1/browser/auth/logout"
    var method: String { self == .health || self == .me ? "GET" : "POST" }
}

/// Native-only transport. Its TLS policy follows AIO's CTOSGateKit/GateClient:
/// exact leaf DER pin plus hostname/validity verification using the paired anchor.
actor HomeAuthClient: HomeAccountAPI {
    let endpoint: HomeEndpoint
    private let testSession: URLSession?
    init(endpoint: HomeEndpoint, testSession: URLSession? = nil) { self.endpoint = endpoint; self.testSession = testSession }

    func checkHealth() async throws {
        struct Health: Decodable { let service: String; let runtime: String; let status: String }
        let value = try Self.decoder().decode(Health.self, from: await request(.health))
        guard value.service == "ctos-home", value.runtime == "rust", value.status == "ok" else { throw HomeAccountError.invalidResponse }
    }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        struct Payload: Encodable { let username: String; let password: String; let deviceName: String }
        guard HomeUser.validUsername(username), !password.isEmpty, password.utf8.count <= 1_024,
              !deviceName.isEmpty, deviceName.unicodeScalars.count <= 64 else { throw HomeAccountError.invalidCredentials }
        let payload = try JSONEncoder().encode(Payload(username: username, password: password, deviceName: deviceName))
        let value = try Self.decoder().decode(HomeAuthResponse.self, from: await request(.login, body: payload))
        try value.validate()
        return value
    }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        let value = try Self.decoder().decode(HomeSessionInfo.self, from: await request(.me, bearer: accessToken))
        try value.user.validate()
        guard !value.session.id.isEmpty, value.session.accessExpiresAt > Date() else { throw HomeAccountError.unauthorized }
        return value
    }
    func register(inviteToken: String, username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse {
        struct Payload: Encodable { let inviteToken: String; let username: String; let password: String; let displayName: String; let deviceName: String }
        guard (12...1_024).contains(password.utf8.count), HomeUser.validUsername(username),
              !displayName.isEmpty, displayName.unicodeScalars.count <= 80,
              displayName.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }),
              !deviceName.isEmpty, deviceName.unicodeScalars.count <= 64 else { throw HomeAccountError.invalidCredentials }
        let payload = try JSONEncoder().encode(Payload(inviteToken: inviteToken, username: username, password: password, displayName: displayName, deviceName: deviceName))
        let value = try Self.decoder().decode(HomeAuthResponse.self, from: await request(.register, body: payload))
        try value.validate()
        return value
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse {
        let body = try JSONEncoder().encode(["refreshToken": refreshToken])
        let value = try Self.decoder().decode(HomeAuthResponse.self, from: await request(.refresh, body: body))
        try value.validate()
        return value
    }
    func logout(refreshToken: String) async throws { _ = try await request(.logout, body: JSONEncoder().encode(["refreshToken": refreshToken])) }

    private func request(_ route: HomeAuthRoute, body: Data? = nil, bearer: String? = nil) async throws -> Data {
        guard body?.count ?? 0 <= 16_384 else { throw HomeAccountError.invalidResponse }
        let url = endpoint.url.appending(path: String(route.rawValue.dropFirst()))
        var request = URLRequest(url: url)
        request.httpMethod = route.method; request.httpBody = body; request.timeoutInterval = route == .health ? 3 : 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("close", forHTTPHeaderField: "Connection")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let bearer {
            guard (32...1_024).contains(bearer.utf8.count), bearer.utf8.allSatisfy({ (33...126).contains($0) }) else { throw HomeAccountError.unauthorized }
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        let delegate = HomePinningDelegate(endpoint: endpoint)
        let session: URLSession
        if let testSession { session = testSession }
        else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil; configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = 15; configuration.timeoutIntervalForResource = 20
            session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }
        defer { if testSession == nil { session.invalidateAndCancel() } }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw HomeAccountError.invalidResponse }
            switch response.statusCode {
            case 200 where route != .logout, 204 where route == .logout: break
            case 401:
                if route == .register { throw HomeAccountError.invitationUnavailable }
                throw route == .login ? HomeAccountError.invalidCredentials : HomeAccountError.unauthorized
            case 409 where route == .register: throw HomeAccountError.usernameUnavailable
            case 403: throw HomeAccountError.forbidden
            case 404, 405: throw HomeAccountError.notConfigured
            case 429: throw HomeAccountError.rateLimited
            case 503: throw HomeAccountError.serviceUnavailable
            case 300..<400: throw HomeAccountError.redirectRejected
            default: throw HomeAccountError.http(response.statusCode)
            }
            if route == .logout { return Data() }
            guard let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased(), type.hasPrefix("application/json") else { throw HomeAccountError.invalidResponse }
            guard response.expectedContentLength <= 1_048_576 else { throw HomeAccountError.responseTooLarge }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 1_048_576 else { throw HomeAccountError.responseTooLarge }
                data.append(byte)
            }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as HomeAccountError { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if delegate.failedTrust { throw HomeAccountError.certificateChanged }
            if error is DecodingError { throw HomeAccountError.invalidResponse }
            throw HomeAccountError.offline
        }
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let text = try value.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: text) else { throw HomeAccountError.invalidResponse }
            return date
        }
        return decoder
    }
}

final class HomePinningDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let endpoint: HomeEndpoint
    private let lock = NSLock()
    private var invalidTrust = false
    var failedTrust: Bool { lock.withLock { invalidTrust } }
    init(endpoint: HomeEndpoint) { self.endpoint = endpoint }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let host = endpoint.url.host, challenge.protectionSpace.host.caseInsensitiveCompare(host) == .orderedSame,
              let trust = challenge.protectionSpace.serverTrust,
              let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = certificates.first,
              Self.accepts(trust: trust, certificate: certificate, endpoint: endpoint) else {
            lock.withLock { invalidTrust = true }
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    static func accepts(trust: SecTrust, certificate: SecCertificate, endpoint: HomeEndpoint) -> Bool {
        let digest = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        guard let host = endpoint.url.host, digest == endpoint.certificateSHA256,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }
}
