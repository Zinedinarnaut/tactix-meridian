#if os(macOS)
import Foundation

struct MacUpdateConfiguration: Equatable, Sendable {
    let feedURL: URL
    let publicKey: Data
}

enum MacUpdateConfigurationError: LocalizedError, Equatable {
    case notConfigured, insecureFeed, invalidPublicKey, missingVerification, unexpectedDownload
    var errorDescription: String? {
        switch self {
        case .notConfigured: "Update delivery is not configured for this build."
        case .insecureFeed: "TACTIX Meridian requires a secure HTTPS update address."
        case .invalidPublicKey: "This build does not contain a valid update verification key."
        case .missingVerification: "This build cannot verify update signatures."
        case .unexpectedDownload: "TACTIX Meridian rejected an update from an unexpected location."
        }
    }
}

/// Trust settings come from the signed app bundle, never downloaded preferences.
enum MacUpdatePolicy {
    static func configuration(info: [String: Any]) throws -> MacUpdateConfiguration {
        guard let address = info["SUFeedURL"] as? String, !address.isEmpty,
              let keyText = info["SUPublicEDKey"] as? String, !keyText.isEmpty else {
            throw MacUpdateConfigurationError.notConfigured
        }
        guard let feed = URL(string: address), safeHTTPS(feed), feed.query == nil else {
            throw MacUpdateConfigurationError.insecureFeed
        }
        guard let key = Data(base64Encoded: keyText), key.count == 32,
              key.contains(where: { $0 != 0 }) else { throw MacUpdateConfigurationError.invalidPublicKey }
        guard info["SURequireSignedFeed"] as? Bool == true,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              (info["SUSignedFeedFailureExpirationInterval"] as? NSNumber)?.doubleValue == 0 else {
            throw MacUpdateConfigurationError.missingVerification
        }
        return MacUpdateConfiguration(feedURL: feed, publicKey: key)
    }

    /// Keep executable downloads on the configured release origin. Sparkle also
    /// checks the signed feed, Ed25519 archive signature and application's identity.
    static func permits(_ url: URL, configuration: MacUpdateConfiguration) -> Bool {
        safeHTTPS(url) && url.query == nil && url.host?.lowercased() == configuration.feedURL.host?.lowercased()
            && (url.port ?? 443) == (configuration.feedURL.port ?? 443)
            && url.path.hasPrefix("/v1/browser/updates/")
    }
    private static func safeHTTPS(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              !host.contains(where: { $0.isWhitespace }), parts.port == nil || parts.port == 443 else { return false }
        return true
    }
}
#endif
