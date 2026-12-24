import Foundation

enum HomeAccountError: LocalizedError, Equatable, Sendable {
    case notInstalled, invalidEndpoint, invalidCertificate, certificateChanged, offline
    case invalidCredentials, unauthorized, forbidden, rateLimited, notConfigured, serviceUnavailable
    case invalidResponse, responseTooLarge, redirectRejected, storageLocked, refreshUnconfirmed
    case http(Int)
    case invitationUnavailable, usernameUnavailable, registrationUnconfirmed

    var errorDescription: String? {
        switch self {
        case .notInstalled: "Private Home is not set up on this Mac. Set up your household service, then try again."
        case .invalidEndpoint, .invalidCertificate: "The local Home service identity could not be verified. Check Private Home on this Mac."
        case .certificateChanged: "The Home service certificate does not match the saved identity. Your sign-in was not sent."
        case .offline: "Private Home is offline. You can keep browsing and try again when your Mac's Home service is reachable."
        case .invalidCredentials: "The username or password was not accepted."
        case .unauthorized: "Your Home session has expired or been revoked. Sign in again."
        case .forbidden: "This household account does not have access to the browser profile."
        case .rateLimited: "Too many sign-in attempts. Wait a minute before trying again."
        case .notConfigured: "Household sign-in is not available yet. Finish setting up Private Home on this Mac."
        case .serviceUnavailable: "The Home account service is not ready. Your browser and local data remain available."
        case .invalidResponse: "Private Home returned an unreadable account response."
        case .responseTooLarge: "The Home account response exceeded its supported size."
        case .redirectRejected: "The Home service tried to redirect sign-in. No redirect was followed."
        case .storageLocked: "Unlock encrypted Meridian storage before restoring or saving your Home session."
        case .refreshUnconfirmed: "Your session refresh could not be confirmed. Sign in again to reconnect safely."
        case .http: "Home couldn’t complete your request. Please try again."
        case .invitationUnavailable: "This invitation is expired or no longer available. Ask your household administrator for a new invitation, or sign in if you already created the account."
        case .usernameUnavailable: "That household username is already in use. Choose another username or sign in."
        case .registrationUnconfirmed: "Home could not confirm account creation. Try signing in with the username and password you just chose."
        }
    }
}

struct HomeEndpoint: Codable, Equatable, Sendable, CustomStringConvertible {
    let url: URL
    let certificateSHA256: String
    var description: String { "HomeEndpoint(local pinned HTTPS)" }

    init(url: URL, certificateSHA256: String) throws {
        guard url.scheme?.lowercased() == "https", let host = url.host,
              Self.isLocalHost(host), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/",
              url.port.map({ (1...65535).contains($0) }) ?? true,
              certificateSHA256.utf8.count == 64,
              certificateSHA256.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw HomeAccountError.invalidEndpoint
        }
        self.url = url
        self.certificateSHA256 = certificateSHA256.lowercased()
    }

    private enum CodingKeys: String, CodingKey { case url, certificateSHA256 }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(url: values.decode(URL.self, forKey: .url), certificateSHA256: values.decode(String.self, forKey: .certificateSHA256))
    }

    static func isLocalHost(_ value: String) -> Bool {
        let value = value.lowercased()
        if ["localhost", "::1", "[::1]"].contains(value) { return true }
        if value.hasSuffix(".local"), value.count <= 253 {
            return value.dropLast(6).split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
                    && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
        }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = pieces.compactMap { UInt8($0) }
        guard pieces.count == 4, bytes.count == 4, zip(pieces, bytes).allSatisfy({ String($0.1) == $0.0 }) else { return false }
        if bytes[0] == 127 { return true }
        guard bytes[3] != 0 && bytes[3] != 255 else { return false }
        return bytes[0] == 10 || bytes[0] == 172 && (16...31).contains(bytes[1]) || bytes[0] == 192 && bytes[1] == 168
    }
}

struct HomeUser: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case admin, member }
    let id: String
    let username: String
    let displayName: String
    let role: Role
    let scopes: [String]
    var title: String { displayName.isEmpty ? username : displayName }

    func validate() throws {
        guard !id.isEmpty, id.utf8.count <= 128, Self.validUsername(username),
              displayName.utf8.count <= 1_024, displayName.unicodeScalars.count <= 80,
              displayName.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }), scopes.count <= 32,
              scopes.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }), scopes.contains("browser:session") else {
            throw HomeAccountError.invalidResponse
        }
    }
    static func validUsername(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        func alphanumeric(_ byte: UInt8) -> Bool { (97...122).contains(byte) || (48...57).contains(byte) }
        return (3...32).contains(bytes.count) && bytes.first.map(alphanumeric) == true
            && bytes.allSatisfy { alphanumeric($0) || [46, 95, 45].contains($0) }
    }
}

struct HomeSessionCredentials: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let id: String
    let accessToken: String
    let accessExpiresAt: Date
    let refreshToken: String
    let refreshExpiresAt: Date
    var description: String { "HomeSessionCredentials(redacted)" }
    var debugDescription: String { description }
    func validate(now: Date = Date()) throws {
        func valid(_ token: String) -> Bool { (32...1_024).contains(token.utf8.count) && token.utf8.allSatisfy { (33...126).contains($0) } }
        guard !id.isEmpty, id.utf8.count <= 128, valid(accessToken), valid(refreshToken),
              accessExpiresAt > now, refreshExpiresAt > now else { throw HomeAccountError.invalidResponse }
    }
}

struct HomeAuthResponse: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let user: HomeUser
    let session: HomeSessionCredentials
    var description: String { "HomeAuthResponse(credentials redacted)" }
    var debugDescription: String { description }
    func validate() throws { try user.validate(); try session.validate() }
}

struct HomeSessionInfo: Codable, Sendable {
    struct Session: Codable, Sendable {
        let id: String
        let accessExpiresAt: Date
        let refreshExpiresAt: Date
    }
    let user: HomeUser
    let session: Session
}

/// Only this authenticated record is persisted; passwords never enter stored state.
struct HomeAccountRecord: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var endpoint: HomeEndpoint
    var account: HomeAuthResponse?
    var refreshPending = false
    var pendingRevocation: String?
    var description: String { "HomeAccountRecord(credentials redacted)" }
    var debugDescription: String { description }
}

enum HomeAccountState: Equatable, Sendable {
    case signedOut, discovering, signingIn, connected, offline, needsSignIn, storageLocked, signingOut, serviceUnavailable
}

struct HomeInvitation: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let version: Int
    let inviteToken: String
    let expiresAt: Date
    let role: HomeUser.Role
    let scopes: [String]
    var description: String { "HomeInvitation(token redacted)" }
    var debugDescription: String { description }
    func validate(now: Date = Date()) throws {
        guard version == 1, (32...1_024).contains(inviteToken.utf8.count),
              inviteToken.utf8.allSatisfy({ (33...126).contains($0) }), expiresAt > now,
              scopes.contains("browser:session") else { throw HomeAccountError.invitationUnavailable }
    }
}
