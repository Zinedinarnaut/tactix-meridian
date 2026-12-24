import CryptoKit
import Foundation
import Security

enum GoogleAuthError: LocalizedError, Sendable, Equatable {
    case notConfigured, invalidResponse, invalidCallback, canceled, unavailable, offline, rateLimited, alreadyLinked, denied
    var errorDescription: String? {
        switch self {
        case .notConfigured: "Google sign-in needs a registered Google OAuth client on the account server. You can use your username and password."
        case .invalidResponse: "Google sign-in returned an invalid response. Start again from TACTIX Meridian."
        case .invalidCallback: "The Google sign-in callback could not be verified. No account was changed."
        case .canceled: "Google sign-in was canceled."
        case .unavailable: "Google sign-in is temporarily unavailable. Try again later."
        case .offline: "Couldn’t reach the account service. Check your connection."
        case .rateLimited: "Too many sign-in attempts. Wait a minute and try again."
        case .alreadyLinked: "This Google account is linked to a different account."
        case .denied: "Google sign-in was not accepted. Start again from TACTIX Meridian."
        }
    }
}

/// The native verifier is never placed in a URL. Callback tickets are useful
/// only with this verifier and, for linking, the original authenticated user.
struct GoogleAuthProof: Sendable {
    let verifier: String
    let state: String
    var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    init() throws { verifier = try Self.random(); state = try Self.random() }
    init(verifier: String, state: String) { self.verifier = verifier; self.state = state }
    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw GoogleAuthError.unavailable }
        return base64URL(Data(bytes))
    }
    static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func opaque(_ value: String) -> Bool { value.utf8.count == 43 && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 } }
    func ticket(from url: URL) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "atlas-auth", parts.host == "google",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.path.isEmpty,
              parts.fragment == nil, let items = parts.queryItems,
              items.allSatisfy({ ["state", "code", "error"].contains($0.name) }), Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state else { throw GoogleAuthError.invalidCallback }
        if items.first(where: { $0.name == "error" })?.value == "canceled" { throw GoogleAuthError.canceled }
        guard items.first(where: { $0.name == "error" }) == nil, let code = items.first(where: { $0.name == "code" })?.value, Self.opaque(code) else { throw GoogleAuthError.invalidCallback }
        return code
    }
}

actor GoogleAuthClient {
    let endpoint: CTOSAccountEndpoint
    private let testSession: URLSession?
    init(endpoint: CTOSAccountEndpoint, testSession: URLSession? = nil) { self.endpoint = endpoint; self.testSession = testSession }
    private struct Status: Decodable { var configured: Bool }
    private struct Started: Decodable { var authorizationURL: URL }
    func isConfigured() async throws -> Bool { let status: Status = try JSONDecoder().decode(Status.self, from: await request("status")); return status.configured }
    func start(proof: GoogleAuthProof, linking: Bool, bearer: String? = nil) async throws -> URL {
        let body = try JSONEncoder().encode(["mode": linking ? "link" : "signIn", "codeChallenge": proof.challenge, "clientState": proof.state])
        let result = try JSONDecoder().decode(Started.self, from: await request("start", body: body, bearer: bearer))
        guard var parts = URLComponents(url: result.authorizationURL, resolvingAgainstBaseURL: false), parts.scheme == "https", parts.host == "accounts.google.com", parts.port == nil,
              parts.path == "/o/oauth2/v2/auth", parts.user == nil, parts.password == nil, parts.fragment == nil else { throw GoogleAuthError.invalidResponse }
        // Rust's form query serializer encodes spaces as '+'. Normalize the raw
        // query before percent-decoding, so an encoded literal %2B stays a '+'.
        // This copy is validation-only; return the original authorization URL.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        guard let items = parts.queryItems, items.count == 9, Set(items.map(\.name)).count == items.count else { throw GoogleAuthError.invalidResponse }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard values["response_type"] == "code", values["code_challenge"] == proof.challenge, values["code_challenge_method"] == "S256",
              values["redirect_uri"] == endpoint.url.appending(path: "v1/browser/auth/google/callback").absoluteString,
              Set((values["scope"] ?? "").split(separator: " ").map(String.init)) == Set(["openid", "email", "profile"]),
              values["prompt"] == "select_account", GoogleAuthProof.opaque(values["state"] ?? ""), GoogleAuthProof.opaque(values["nonce"] ?? ""),
              values["client_id"]?.hasSuffix(".apps.googleusercontent.com") == true else { throw GoogleAuthError.invalidResponse }
        return result.authorizationURL
    }
    func exchange(ticket: String, proof: GoogleAuthProof, bearer: String? = nil) async throws -> HomeAuthResponse {
        guard GoogleAuthProof.opaque(ticket) else { throw GoogleAuthError.invalidCallback }
        #if os(macOS)
        let device = "TACTIX Meridian for Mac"
        #else
        let device = "TACTIX Meridian for iPhone"
        #endif
        let body = try JSONEncoder().encode(["code": ticket, "codeVerifier": proof.verifier, "deviceName": device])
        let result = try CTOSAccountClient.decoder().decode(HomeAuthResponse.self, from: await request("exchange", body: body, bearer: bearer))
        try result.validate(); return result
    }
    private func request(_ route: String, body: Data? = nil, bearer: String? = nil) async throws -> Data {
        var request = URLRequest(url: endpoint.url.appending(path: "v1/browser/auth/google/" + route))
        request.httpMethod = body == nil ? "GET" : "POST"; request.httpBody = body; request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept"); request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let bearer {
            guard bearer.utf8.count <= 1_024, bearer.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CTOSAccountError.unauthorized }
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        let delegate = CTOSAccountRedirectDelegate()
        let config = URLSessionConfiguration.ephemeral
        #if os(macOS)
        AtlasMesh.current.configure(config, for: .services)
        #endif
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForResource = 30
        let session = testSession ?? URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { if testSession == nil { session.invalidateAndCancel() } }
        do {
            let (bytes, rawResponse) = try await session.bytes(for: request, delegate: delegate)
            defer { bytes.task.cancel() }
            guard let response = rawResponse as? HTTPURLResponse else { throw GoogleAuthError.invalidResponse }
            switch response.statusCode {
            case 200: break
            case 401: throw CTOSAccountError.unauthorized
            case 403: throw GoogleAuthError.denied
            case 409: throw GoogleAuthError.alreadyLinked
            case 429: throw GoogleAuthError.rateLimited
            case 503: throw GoogleAuthError.notConfigured
            default: throw GoogleAuthError.unavailable
            }
            guard response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?.lowercased() == "application/json", response.expectedContentLength <= 65_536 else { throw GoogleAuthError.invalidResponse }
            var data = Data()
            for try await byte in bytes { try Task.checkCancellation(); guard data.count < 65_536 else { throw GoogleAuthError.invalidResponse }; data.append(byte) }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as GoogleAuthError { throw error }
        catch let error as CTOSAccountError { throw error }
        catch { if Task.isCancelled { throw CancellationError() }; throw GoogleAuthError.offline }
    }
}
