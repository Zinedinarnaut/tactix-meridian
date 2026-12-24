import Foundation
import Testing
@testable import Atlas

@Suite("Mac release trust")
struct MacUpdatePolicyTests {
    private var trustedInfo: [String: Any] {
        ["SUFeedURL": "https://updates.example/v1/browser/updates/macos/appcast.xml",
         "SUPublicEDKey": Data(repeating: 42, count: 32).base64EncodedString(),
         "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
         "SUSignedFeedFailureExpirationInterval": 0]
    }
    @Test("HTTPS feed and same-origin executable downloads are accepted")
    func verifiedOrigin() throws {
        let config = try MacUpdatePolicy.configuration(info: trustedInfo)
        #expect(MacUpdatePolicy.permits(URL(string: "https://updates.example/v1/browser/updates/macos/Atlas-19.zip")!, configuration: config))
        #expect(MacUpdatePolicy.permits(URL(string: "https://UPDATES.EXAMPLE:443/v1/browser/updates/macos/notes.html")!, configuration: config))
    }
    @Test("Transport downgrade, credentialed URLs and unrelated downloads are refused")
    func unexpectedOrigins() throws {
        let config = try MacUpdatePolicy.configuration(info: trustedInfo)
        for address in ["http://updates.example/v1/browser/updates/macos/Atlas.zip",
                        "https://evil.example/v1/browser/updates/macos/Atlas.zip",
                        "https://updates.example:444/v1/browser/updates/macos/Atlas.zip",
                        "https://user:password@updates.example/v1/browser/updates/macos/Atlas.zip",
                        "https://updates.example/v1/browser/updates/macos/Atlas.zip?token=private",
                        "https://updates.example/v1/browser/updates/macos/Atlas.zip#fragment",
                        "https://updates.example/account/Atlas.zip"] {
            #expect(!MacUpdatePolicy.permits(URL(string: address)!, configuration: config))
        }
    }
    @Test("Missing or weakened signature settings fail closed")
    func verificationRequired() throws {
        for key in ["SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SUSignedFeedFailureExpirationInterval"] {
            var info = trustedInfo
            info.removeValue(forKey: key)
            #expect(throws: MacUpdateConfigurationError.missingVerification) { try MacUpdatePolicy.configuration(info: info) }
        }
        var fallback = trustedInfo
        fallback["SUSignedFeedFailureExpirationInterval"] = 1
        #expect(throws: MacUpdateConfigurationError.missingVerification) { try MacUpdatePolicy.configuration(info: fallback) }
    }
    @Test("Malformed trust keys and unsafe feeds cannot start the updater")
    func malformedConfiguration() throws {
        for text in ["invalid", Data(repeating: 0, count: 32).base64EncodedString(), Data(repeating: 42, count: 31).base64EncodedString()] {
            var info = trustedInfo; info["SUPublicEDKey"] = text
            #expect(throws: MacUpdateConfigurationError.invalidPublicKey) { try MacUpdatePolicy.configuration(info: info) }
        }
        var insecure = trustedInfo; insecure["SUFeedURL"] = "http://updates.example/appcast.xml"
        #expect(throws: MacUpdateConfigurationError.insecureFeed) { try MacUpdatePolicy.configuration(info: insecure) }
        #expect(throws: MacUpdateConfigurationError.notConfigured) { try MacUpdatePolicy.configuration(info: [:]) }
    }
}
