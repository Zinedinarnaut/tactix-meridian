import CryptoKit
import Foundation

enum CTOSPasskeyAvailability: Equatable, Sendable {
    case ready, stableAddressRequired, unavailable, unreachable

    var explanation: String? {
        switch self {
        case .ready: nil
        case .stableAddressRequired: "Passkeys and security keys need a permanent account service address."
        case .unavailable: "Passkeys are unavailable on this account service."
        case .unreachable: "Couldn't check passkey availability."
        }
    }
}

enum CTOSPasskeyError: LocalizedError, Equatable {
    case passwordRejected, noCredential, expired, failed, browserUnavailable

    var errorDescription: String? {
        switch self {
        case .passwordRejected: "Your current password was not accepted."
        case .noCredential: "A passkey is unavailable for that sign-in. Use your password or try another username."
        case .expired: "This passkey request expired. Start again."
        case .failed: "TACTIX Meridian couldn't confirm that passkey or security key. Try again."
        case .browserUnavailable: "TACTIX Meridian couldn't open the verification page in your browser."
        }
    }
}

struct CTOSPasskeyCredential: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let createdAt: Date
}

struct CTOSPasskeyProof: Sendable, CustomStringConvertible {
    fileprivate let verifier: String
    let challenge: String

    init() {
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        verifier = Self.base64URL(bytes)
        challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    var description: String { "CTOSPasskeyProof(redacted)" }
}

struct CTOSPasskeyFlow: Sendable, CustomStringConvertible {
    fileprivate let id: String
    fileprivate let proof: CTOSPasskeyProof
    fileprivate let endpoint: CTOSAccountEndpoint
    let verificationURL: URL
    let deadline: ContinuousClock.Instant

    fileprivate init(id: String, proof: CTOSPasskeyProof, endpoint: CTOSAccountEndpoint, deadline: ContinuousClock.Instant) throws {
        guard id.utf8.count == 43, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }), var url = URLComponents(url: endpoint.url.appending(path: "v1/browser/passkeys/verify"), resolvingAgainstBaseURL: false) else {
            throw CTOSAccountError.invalidResponse
        }
        url.fragment = id
        guard let verificationURL = url.url else { throw CTOSAccountError.invalidResponse }
        self.id = id
        self.proof = proof
        self.endpoint = endpoint
        self.verificationURL = verificationURL
        self.deadline = deadline
    }

    var description: String { "CTOSPasskeyFlow(redacted)" }
}

struct CTOSPasskeyExchange: Decodable, Sendable {
    enum Status: String, Decodable, Sendable { case pending, complete, failed }
    let status: Status
    let account: HomeAuthResponse?
}

protocol CTOSAccountAPI: Sendable {
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse
    func me(accessToken: String) async throws -> HomeSessionInfo
    func refresh(refreshToken: String) async throws -> HomeAuthResponse
    func logout(refreshToken: String) async throws
}

actor CTOSAccountClient: CTOSAccountAPI {
    let endpoint: CTOSAccountEndpoint
    private let testSession: URLSession?
    init(endpoint: CTOSAccountEndpoint, testSession: URLSession? = nil) { self.endpoint = endpoint; self.testSession = testSession }
    private enum Route: String {
        case login, register, me, refresh, logout
        case passkeyStatus = "status", passkeyStart = "start", passkeyExchange = "exchange"
        case passkeyCredentials = "credentials", passkeyRemove = "remove"

        var path: String {
            switch self {
            case .login, .register, .me, .refresh, .logout: "v1/browser/auth/" + rawValue
            default: "v1/browser/passkeys/" + rawValue
            }
        }
        var method: String { [.me, .passkeyStatus, .passkeyCredentials].contains(self) ? "GET" : "POST" }
        var returnsNoContent: Bool { self == .logout || self == .passkeyRemove }
    }
    func login(username: String, password: String, deviceName: String) async throws -> HomeAuthResponse {
        guard HomeUser.validUsername(username), !password.isEmpty, password.utf8.count <= 1_024, Self.validName(deviceName, limit: 64) else { throw CTOSAccountError.invalidCredentials }
        return try await signIn(.login, body: JSONEncoder().encode(["username": username, "password": password, "deviceName": deviceName]))
    }
    func register(username: String, password: String, displayName: String, deviceName: String) async throws -> HomeAuthResponse {
        guard HomeUser.validUsername(username), (12...1_024).contains(password.utf8.count),
              Self.validName(displayName, limit: 80), Self.validName(deviceName, limit: 64) else { throw CTOSAccountError.invalidCredentials }
        // Public ctOS registration never sends a household invitation or scope.
        return try await signIn(.register, body: JSONEncoder().encode(["username": username, "password": password, "displayName": displayName, "deviceName": deviceName]))
    }
    func me(accessToken: String) async throws -> HomeSessionInfo {
        let info: HomeSessionInfo = try Self.decode(from: await request(.me, bearer: accessToken))
        do { try info.user.validate() } catch { throw CTOSAccountError.invalidResponse }
        guard !info.session.id.isEmpty, info.session.id.utf8.count <= 128,
              info.session.accessExpiresAt > Date(), info.session.refreshExpiresAt > Date() else { throw CTOSAccountError.unauthorized }
        return info
    }
    func refresh(refreshToken: String) async throws -> HomeAuthResponse {
        guard Self.validToken(refreshToken) else { throw CTOSAccountError.unauthorized }
        return try await signIn(.refresh, body: JSONEncoder().encode(["refreshToken": refreshToken]))
    }
    func logout(refreshToken: String) async throws {
        guard Self.validToken(refreshToken) else { throw CTOSAccountError.unauthorized }
        _ = try await request(.logout, body: JSONEncoder().encode(["refreshToken": refreshToken]))
    }
    func passkeyAvailability() async -> CTOSPasskeyAvailability {
        if endpoint.isTemporaryTunnel { return .stableAddressRequired }
        struct Response: Decodable { let available: Bool }
        do {
            let response: Response = try Self.decode(from: await request(.passkeyStatus))
            return response.available ? .ready : .unavailable
        } catch CTOSAccountError.http(404) {
            return .unavailable
        } catch {
            return .unreachable
        }
    }
    func startPasskeySignIn(username: String) async throws -> CTOSPasskeyFlow {
        guard HomeUser.validUsername(username) else { throw CTOSAccountError.invalidCredentials }
        do { return try await startPasskey(["kind": "signIn", "username": username]) }
        catch CTOSAccountError.http(404) { throw CTOSPasskeyError.noCredential }
    }
    func startPasskeyRegistration(name: String, password: String, bearer: String) async throws -> CTOSPasskeyFlow {
        guard Self.validName(name, limit: 64), Self.validPassword(password) else { throw CTOSAccountError.invalidCredentials }
        do { return try await startPasskey(["kind": "register", "name": name, "password": password], bearer: bearer) }
        catch CTOSAccountError.forbidden { throw CTOSPasskeyError.passwordRejected }
    }
    private func startPasskey(_ fields: [String: String], bearer: String? = nil) async throws -> CTOSPasskeyFlow {
        struct Response: Decodable { let flowId: String }
        let proof = CTOSPasskeyProof()
        let deadline = ContinuousClock.now + .seconds(300)
        var fields = fields
        fields["codeChallenge"] = proof.challenge
        let response: Response = try Self.decode(from: await request(.passkeyStart, body: JSONEncoder().encode(fields), bearer: bearer))
        return try CTOSPasskeyFlow(id: response.flowId, proof: proof, endpoint: endpoint, deadline: deadline)
    }
    func exchangePasskey(_ flow: CTOSPasskeyFlow, bearer: String? = nil) async throws -> CTOSPasskeyExchange {
        guard flow.endpoint == endpoint else { throw CTOSAccountError.invalidEndpoint }
        let body = try JSONEncoder().encode(["flowId": flow.id, "codeVerifier": flow.proof.verifier])
        do { return try Self.decode(from: await request(.passkeyExchange, body: body, bearer: bearer)) }
        catch CTOSAccountError.http(410) { throw CTOSPasskeyError.expired }
    }
    func passkeyCredentials(bearer: String) async throws -> [CTOSPasskeyCredential] {
        struct Response: Decodable { let credentials: [CTOSPasskeyCredential] }
        let response: Response = try Self.decode(from: await request(.passkeyCredentials, bearer: bearer))
        let credentials = response.credentials
        guard credentials.count <= 100, Set(credentials.map(\.id)).count == credentials.count,
              credentials.allSatisfy({ Self.validName($0.name, limit: 64) }) else { throw CTOSAccountError.invalidResponse }
        return credentials
    }
    func removePasskey(id: UUID, password: String, bearer: String) async throws {
        guard Self.validPassword(password) else { throw CTOSAccountError.invalidCredentials }
        let body = try JSONEncoder().encode(["id": id.uuidString.lowercased(), "password": password])
        do { _ = try await request(.passkeyRemove, body: body, bearer: bearer) }
        catch CTOSAccountError.forbidden { throw CTOSPasskeyError.passwordRejected }
    }
    private static func validPassword(_ value: String) -> Bool { (1...1_024).contains(value.utf8.count) }
    private func signIn(_ route: Route, body: Data) async throws -> HomeAuthResponse {
        let response: HomeAuthResponse = try Self.decode(from: await request(route, body: body))
        do { try response.validate() } catch { throw CTOSAccountError.invalidResponse }
        return response
    }
    private static func validToken(_ value: String) -> Bool { (32...1_024).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) } }
    private static func decode<T: Decodable>(from data: Data) throws -> T {
        do { return try decoder().decode(T.self, from: data) }
        catch { throw CTOSAccountError.invalidResponse }
    }
    private static func validName(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.unicodeScalars.count <= limit && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
    private func request(_ route: Route, body: Data? = nil, bearer: String? = nil) async throws -> Data {
        try await transport(path: route.path, method: route.method, route: route, body: body, bearer: bearer)
    }
    #if os(macOS)
    func dotRequest(_ command: DotCloudCommand, bearer: String) async throws -> DotCloudState {
        let data = try await transport(path: command.path, method: command.method, route: nil,
                                       body: command.payload(), bearer: bearer)
        return try DotCloudState.decode(data)
    }
    func dotAgent(_ command: DotAgentCommand, bearer: String) async throws -> DotAgentResult {
        let data = try await transport(path: command.path, method: command.method, route: nil,
                                       body: command.payload(), bearer: bearer)
        return try command.decode(data)
    }
    func dotStreamRequest(bearer: String) throws -> URLRequest {
        try dotSocketRequest(bearer: bearer, path: "/v1/browser/dot/browser/stream")
    }
    func dotEventRequest(bearer: String) throws -> URLRequest {
        try dotSocketRequest(bearer: bearer, path: "/v1/browser/dot/events")
    }
    private func dotSocketRequest(bearer: String, path: String) throws -> URLRequest {
        guard Self.validToken(bearer) else { throw CTOSAccountError.unauthorized }
        var parts = URLComponents(url: endpoint.url, resolvingAgainstBaseURL: false)
        parts?.scheme = "wss"
        parts?.path = path
        guard let url = parts?.url else { throw CTOSAccountError.invalidEndpoint }
        guard !AtlasMesh.current.enabled || AtlasMesh.accepts(url) else { throw CTOSAccountError.invalidEndpoint }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }
    func closeDotBrowser(_ session: UUID, bearer: String) async throws {
        struct Receipt: Decodable { let session: UUID; let error: DotBrowserFailure? }
        let body = try JSONEncoder().encode(["op": "close", "session": session.uuidString.lowercased()])
        let receipt: Receipt = try Self.decode(from: await transport(path: "v1/browser/dot/browser",
            method: "POST", route: nil, body: body, bearer: bearer))
        guard receipt.session == session, receipt.error == nil || receipt.error == .expired else {
            throw CTOSAccountError.invalidResponse
        }
    }
    func dotBrowserStream(_ session: UUID, bearer: String) async throws -> DotBrowserConnection {
        let request = try dotStreamRequest(bearer: bearer)
        return try await DotBrowserLAN.connect(DotBrowserLAN.current(for: endpoint)) { lan in
            try await DotBrowserSocket(request: request, session: session, lan: lan).start()
        }
    }
    func dotBrowserRead(_ command: DotSkillBrowserCommand, bearer: String) async throws -> DotSkillBrowserFrame {
        let data = try await transport(path: "v1/browser/dot/browser", method: "POST", route: nil,
                                       body: command.payload(), bearer: bearer)
        return try Self.decode(from: data)
    }
    #endif
    private func transport(path: String, method: String, route: Route?, body: Data?, bearer: String?) async throws -> Data {
        guard body?.count ?? 0 <= 8_192 else { throw CTOSAccountError.invalidCredentials }
        var request = URLRequest(url: endpoint.url.appending(path: path))
        request.httpMethod = method; request.httpBody = body
        request.timeoutInterval = route == .refresh ? 10 : 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let bearer {
            guard Self.validToken(bearer) else { throw CTOSAccountError.unauthorized }
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        let delegate = CTOSAccountRedirectDelegate()
        let session: URLSession
        if let testSession { session = testSession }
        else {
            let configuration = URLSessionConfiguration.ephemeral
            #if os(macOS)
            AtlasMesh.current.configure(configuration, for: path.hasPrefix("v1/browser/dot/") ? .dot : .services)
            #endif
            configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil; configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            // A submitted one-use rotation may be completing while Atlas quits.
            configuration.timeoutIntervalForRequest = request.timeoutInterval
            configuration.timeoutIntervalForResource = route == .refresh ? 12 : 20
            // No custom trust delegate, local certificate anchor or TLS bypass.
            session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }
        defer { if testSession == nil { session.invalidateAndCancel() } }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw CTOSAccountError.invalidResponse }
            switch response.statusCode {
            case 200 where route?.returnsNoContent != true, 204 where route?.returnsNoContent == true: break
            case 401: throw route == .login ? CTOSAccountError.invalidCredentials : .unauthorized
            case 403: throw CTOSAccountError.forbidden
            case 409 where route == .register: throw CTOSAccountError.usernameUnavailable
            case 429: throw CTOSAccountError.rateLimited
            case 500...599: throw CTOSAccountError.unavailable
            case 300..<400: throw CTOSAccountError.redirectRejected
            default: throw CTOSAccountError.http(response.statusCode)
            }
            if route?.returnsNoContent == true { return Data() }
            guard response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json" else { throw CTOSAccountError.invalidResponse }
            guard response.expectedContentLength <= 1_048_576 else { throw CTOSAccountError.responseTooLarge }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 1_048_576 else { throw CTOSAccountError.responseTooLarge }
                data.append(byte)
            }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as CTOSAccountError { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw CTOSAccountError.offline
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
            guard let date = formatter.date(from: text) else { throw CTOSAccountError.invalidResponse }
            return date
        }
        return decoder
    }
}

/// Redirect rejection is the only transport customization. URLSession performs
/// its normal system CA, certificate validity and hostname verification.
final class CTOSAccountRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
