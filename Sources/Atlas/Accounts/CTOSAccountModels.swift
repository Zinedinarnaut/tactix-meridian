import CryptoKit
import Foundation

enum CTOSAccountError: LocalizedError, Equatable, Sendable {
    case notConfigured, invalidEndpoint, invalidCredentials, usernameUnavailable
    case unauthorized, forbidden, rateLimited, unavailable, offline, invalidResponse
    case responseTooLarge, redirectRejected, storageLocked, refreshUnconfirmed, registrationUnconfirmed
    case http(Int)
    var errorDescription: String? {
        switch self {
        case .notConfigured: "Online account service is not configured. You can keep browsing without signing in."
        case .invalidEndpoint: "The account service address is invalid. No sign-in was sent."
        case .invalidCredentials: "The username or password was not accepted."
        case .usernameUnavailable: "That username is already in use. Choose another username or sign in."
        case .unauthorized: "Your session has expired or been revoked. Sign in again."
        case .forbidden: "This account does not have access to TACTIX Meridian sign-in."
        case .rateLimited: "Too many attempts. Wait a minute before trying again."
        case .unavailable: "The account service is temporarily unavailable. Your saved data has been preserved."
        case .offline: "Couldn’t reach the account service. Check your connection and try again."
        case .invalidResponse: "The account service returned an unreadable response."
        case .responseTooLarge: "The account response exceeded its supported size."
        case .redirectRejected: "The account service tried to redirect sign-in. No redirect was followed."
        case .storageLocked: "Unlock encrypted storage to save or restore your account."
        case .refreshUnconfirmed: "Sign in again to reconnect this profile. Your saved tabs and bookmarks are still on this device."
        case .registrationUnconfirmed: "Account creation could not be confirmed. Try signing in with the username and password you chose."
        case .http: "TACTIX Meridian couldn’t complete your request. Please try again."
        }
    }
}

/// An account origin is configured by the app, separately from pinned LAN Home.
/// Normal HTTPS system certificate/hostname validation remains mandatory.
struct CTOSAccountEndpoint: Codable, Equatable, Sendable, CustomStringConvertible {
    let url: URL
    init(url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw CTOSAccountError.invalidEndpoint
        }
        var normalized = URLComponents()
        normalized.scheme = "https"; normalized.host = host.lowercased()
        normalized.port = parts.port == 443 ? nil : parts.port
        guard let value = normalized.url else { throw CTOSAccountError.invalidEndpoint }
        self.url = value
    }
    var origin: String { url.absoluteString }
    var isTemporaryTunnel: Bool { url.host?.hasSuffix(".trycloudflare.com") == true }
    var recordKey: String {
        "ctos-online-account-" + SHA256.hash(data: Data(origin.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var cleanupRecordKey: String { recordKey + "-cleanup" }
    var description: String { "CTOSAccountEndpoint(HTTPS account service)" }
    private enum CodingKeys: String, CodingKey { case url }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(url: values.decode(URL.self, forKey: .url))
    }
}

enum CTOSAccountConfiguration {
    static let bundleKey = "CTOSAccountServiceURL"
    static let environmentKey = "CTOS_ACCOUNT_SERVICE_URL"
    static func endpoint(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> CTOSAccountEndpoint? {
        var value = bundle.object(forInfoDictionaryKey: bundleKey) as? String
        #if DEBUG
        // Development override only; release clients use the signed app config.
        if let development = environment[environmentKey], !development.isEmpty { value = development }
        #endif
        guard let value, !value.isEmpty, let url = URL(string: value) else { return nil }
        return try? CTOSAccountEndpoint(url: url)
    }
}

enum CTOSAccountState: Equatable, Sendable {
    case unconfigured, signedOut, signingIn, connected, offline, needsSignIn, storageLocked, signingOut, unavailable
}

struct CTOSAccountRecord: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var endpoint: CTOSAccountEndpoint
    var account: HomeAuthResponse?
    var refreshPending = false
    var pendingRevocation: String? = nil
    var description: String { "CTOSAccountRecord(credentials redacted)" }
    var debugDescription: String { description }
}

struct CTOSAccountRevocation: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var sessionID: String
    var refreshToken: String
    var description: String { "CTOSAccountRevocation(credentials redacted)" }
    var debugDescription: String { description }
}
struct CTOSAccountCleanupQueue: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var endpoint: CTOSAccountEndpoint
    var revocations: [CTOSAccountRevocation]
    var description: String { "CTOSAccountCleanupQueue(credentials redacted)" }
    var debugDescription: String { description }
}
