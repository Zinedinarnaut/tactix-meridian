import Foundation
import Testing
@testable import Atlas

@Suite("Google native authentication proof", .serialized)
struct GoogleAuthTests {
    @Test func pkceMatchesPublishedRFCVectorAndRandomProofsAreDistinct() throws {
        let fixture = GoogleAuthProof(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: String(repeating: "s", count: 43))
        #expect(fixture.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let first = try GoogleAuthProof(), second = try GoogleAuthProof()
        #expect(GoogleAuthProof.opaque(first.verifier) && GoogleAuthProof.opaque(first.state) && GoogleAuthProof.opaque(first.challenge))
        #expect(first.verifier != first.state && first.verifier != second.verifier && first.state != second.state)
    }
    @Test func callbackRequiresExactRouteUniqueFieldsMatchingStateAndOpaqueTicket() throws {
        let state = String(repeating: "s", count: 43), ticket = String(repeating: "t", count: 43)
        let proof = GoogleAuthProof(verifier: String(repeating: "v", count: 43), state: state)
        #expect(try proof.ticket(from: #require(URL(string: "atlas-auth://google?state=\(state)&code=\(ticket)"))) == ticket)
        for text in [
            "https://google?state=\(state)&code=\(ticket)", "atlas-auth://evil?state=\(state)&code=\(ticket)",
            "atlas-auth://google/extra?state=\(state)&code=\(ticket)", "atlas-auth://user@google?state=\(state)&code=\(ticket)",
            "atlas-auth://google:123?state=\(state)&code=\(ticket)", "atlas-auth://google?state=wrong&code=\(ticket)",
            "atlas-auth://google?state=\(state)&state=\(state)&code=\(ticket)", "atlas-auth://google?state=\(state)&code=\(ticket)&accessToken=secret",
            "atlas-auth://google?state=\(state)&code=short", "atlas-auth://google?state=\(state)&code=\(ticket)#extra"
        ] { #expect(throws: GoogleAuthError.invalidCallback) { _ = try proof.ticket(from: #require(URL(string: text))) } }
        #expect(throws: GoogleAuthError.canceled) { _ = try proof.ticket(from: #require(URL(string: "atlas-auth://google?state=\(state)&error=canceled"))) }
    }
    @Test func nativeStartKeepsVerifierOutOfURLAndNeverAcceptsAnArbitraryBrowserHost() async throws {
        let (api, session) = try client()
        defer { session.invalidateAndCancel() }
        let proof = GoogleAuthProof(verifier: String(repeating: "v", count: 43), state: String(repeating: "s", count: 43))
        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = ["client_id": "synthetic.apps.googleusercontent.com", "redirect_uri": "https://accounts.google-fixture.test/v1/browser/auth/google/callback", "response_type": "code", "scope": "openid email profile", "state": String(repeating: "g", count: 43), "nonce": String(repeating: "n", count: 43), "code_challenge": proof.challenge, "code_challenge_method": "S256", "prompt": "select_account"].map { URLQueryItem(name: $0.key, value: $0.value) }
        GoogleHTTPFixture.configure(status: 200, json: ["authorizationURL": auth.url!.absoluteString])
        let url = try await api.start(proof: proof, linking: false)
        let captured = try #require(GoogleHTTPFixture.last)
        #expect(captured.request.url?.path == "/v1/browser/auth/google/start")
        #expect(captured.request.url?.query == nil && !url.absoluteString.contains(proof.verifier))
        let body = try #require(JSONSerialization.jsonObject(with: captured.body) as? [String: String])
        #expect(body == ["mode": "signIn", "codeChallenge": proof.challenge, "clientState": proof.state])
        #expect(captured.request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(captured.request.value(forHTTPHeaderField: "Origin") == nil)
        for (key, value) in [("scope", "openid email profile https://www.googleapis.com/auth/drive"), ("redirect_uri", "https://evil.example/callback"), ("code_challenge", "wrong-proof"), ("prompt", "none")] {
            var bad = auth
            bad.queryItems = bad.queryItems?.map { $0.name == key ? URLQueryItem(name: key, value: value) : $0 }
            GoogleHTTPFixture.configure(status: 200, json: ["authorizationURL": bad.url!.absoluteString])
            do { _ = try await api.start(proof: proof, linking: false); Issue.record("Accepted mismatched authorization request") }
            catch { #expect(error as? GoogleAuthError == .invalidResponse) }
        }
        for forbidden in ["https://evil.example/login", "http://accounts.google.com/o/oauth2/v2/auth", "https://accounts.google.com.evil.example/o/oauth2/v2/auth", "https://user@accounts.google.com/o/oauth2/v2/auth", "https://accounts.google.com:123/o/oauth2/v2/auth"] {
            GoogleHTTPFixture.configure(status: 200, json: ["authorizationURL": forbidden])
            do { _ = try await api.start(proof: proof, linking: false); Issue.record("Accepted arbitrary authorization URL") }
            catch { #expect(error as? GoogleAuthError == .invalidResponse) }
        }
    }
    @Test func rustFormEncodedScopesAreAcceptedWithoutRewritingAuthorizationURL() async throws {
        let (api, session) = try client(); defer { session.invalidateAndCancel() }
        let proof = GoogleAuthProof(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: String(repeating: "s", count: 43))
        // Rust url::Url::query_pairs_mut uses application/x-www-form-urlencoded,
        // whereas URLComponents.queryItems alone does not treat '+' as a space.
        let fixture = rustAuthorizationURL(proof: proof, scope: "openid+email+profile")
        GoogleHTTPFixture.configure(status: 200, json: ["authorizationURL": fixture])
        let authorization = try await api.start(proof: proof, linking: false)
        #expect(authorization.absoluteString == fixture)
        #expect(authorization.absoluteString.contains("scope=openid+email+profile"))
    }
    @Test func encodedLiteralPlusCannotBecomeAScopeSeparator() async throws {
        let (api, session) = try client(); defer { session.invalidateAndCancel() }
        let proof = GoogleAuthProof(verifier: String(repeating: "v", count: 43), state: String(repeating: "s", count: 43))
        for scope in ["openid%2Bemail%2Bprofile", "openid%2Bemail+profile", "openid%252Bemail%252Bprofile"] {
            GoogleHTTPFixture.configure(status: 200, json: ["authorizationURL": rustAuthorizationURL(proof: proof, scope: scope)])
            do { _ = try await api.start(proof: proof, linking: false); Issue.record("An encoded literal plus became a scope separator") }
            catch { #expect(error as? GoogleAuthError == .invalidResponse) }
        }
    }
    private func rustAuthorizationURL(proof: GoogleAuthProof, scope: String) -> String {
        "https://accounts.google.com/o/oauth2/v2/auth?client_id=synthetic.apps.googleusercontent.com&redirect_uri=https%3A%2F%2Faccounts.google-fixture.test%2Fv1%2Fbrowser%2Fauth%2Fgoogle%2Fcallback&response_type=code&scope=\(scope)&state=\(String(repeating: "g", count: 43))&nonce=\(String(repeating: "n", count: 43))&code_challenge=\(proof.challenge)&code_challenge_method=S256&prompt=select_account"
    }
    @Test func unconfiguredServiceIsHonestAndLinkBearerIsOnlyInHeader() async throws {
        let (api, session) = try client(); defer { session.invalidateAndCancel() }
        GoogleHTTPFixture.configure(status: 200, json: ["configured": false])
        #expect(try await !api.isConfigured())
        GoogleHTTPFixture.configure(status: 503, json: ["error": "not configured"])
        do { _ = try await api.start(proof: GoogleAuthProof(), linking: true, bearer: "synthetic-atlas-access-token-123456789"); Issue.record("Expected unavailable") }
        catch { #expect(error as? GoogleAuthError == .notConfigured) }
        let captured = try #require(GoogleHTTPFixture.last)
        #expect(captured.request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-atlas-access-token-123456789")
        #expect(!captured.body.contains(Data("synthetic-atlas-access-token".utf8)))
        #expect(captured.request.url?.query == nil)
    }
    private func client() throws -> (GoogleAuthClient, URLSession) {
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://accounts.google-fixture.test")))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GoogleHTTPFixture.self]
        let session = URLSession(configuration: config)
        return (GoogleAuthClient(endpoint: endpoint, testSession: session), session)
    }
}

/// Synthetic HTTP only; no Google requests, real account, Keychain or UI.
private final class GoogleHTTPFixture: URLProtocol, @unchecked Sendable {
    struct Captured { let request: URLRequest; let body: Data }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var data = Data()
    nonisolated(unsafe) private static var captured: Captured?
    static var last: Captured? { lock.withLock { captured } }
    static func configure(status: Int, json: [String: Any]) { lock.withLock { self.status = status; data = try! JSONSerialization.data(withJSONObject: json); captured = nil } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; body.append(contentsOf: buffer.prefix(count)) }
        }
        let reply = Self.lock.withLock { Self.captured = Captured(request: request, body: body); return (Self.status, Self.data) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.1); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
