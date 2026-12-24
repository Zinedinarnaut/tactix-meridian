import CryptoKit
import Foundation

extension Notification.Name { static let atlasProfileMediaChanged = Notification.Name("Atlas.ProfileMediaChanged") }

enum ProfileMediaKind: String, Codable, CaseIterable, Sendable { case avatar, banner, decoration }

@MainActor protocol ProfileMediaLibrary: AnyObject {
    func readMedia(_ kind: ProfileMediaKind, userID: String) throws -> Data?
    /// Returns false if the user changed this asset while the remote image was being decoded.
    func applyMedia(_ data: Data?, kind: ProfileMediaKind, userID: String, ifCurrent expected: Data?) async throws -> Bool
}

struct ProfileMediaMutation: Codable, Sendable {
    var version = 1
    var baseRevision: Int64
    var mutationId: UUID
    var deleted: Bool
    var dataBase64: String?
    var data: Data? { dataBase64.flatMap { Data(base64Encoded: $0) } }
}

struct ProfileMediaRecord: Codable, Sendable {
    var version = 1
    var kind: ProfileMediaKind
    var revision: Int64
    var deleted: Bool
    var dataBase64: String?
    var updatedAt: String?
    var mutationId: UUID?
    var data: Data? { dataBase64.flatMap { Data(base64Encoded: $0) } }

    func validate(kind expected: ProfileMediaKind) throws {
        guard version == 1, kind == expected, revision >= 0,
              updatedAt.map({ BrowserSyncWire.date($0) != nil }) ?? (revision == 0),
              deleted ? dataBase64 == nil : (data.map { !$0.isEmpty && $0.count <= 5 * 1_024 * 1_024 } ?? false),
              revision != 0 || (deleted && dataBase64 == nil && mutationId == nil) else { throw ProfileMediaError.invalidResponse }
        if kind == .decoration, !deleted {
            guard let data, (try? AvatarDecorationSelection.decode(data)) != nil else { throw ProfileMediaError.invalidResponse }
        }
    }
}

struct ProfileMediaPutResult: Sendable { var accepted: Bool; var record: ProfileMediaRecord }
protocol ProfileMediaAPI: Sendable {
    func fetch(_ kind: ProfileMediaKind, revision: Int64?, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaRecord?
    func put(_ mutation: ProfileMediaMutation, kind: ProfileMediaKind, endpoint: CTOSAccountEndpoint, accessToken: String) async throws -> ProfileMediaPutResult
}

struct ProfileMediaAssetState: Codable {
    var revision: Int64 = 0
    var initialized = false
    var observedDigest: String?
    var pending: ProfileMediaMutation?
    var incoming: ProfileMediaIncoming?
}
struct ProfileMediaIncoming: Codable {
    var record: ProfileMediaRecord
    var expectedDigest: String?
}
struct ProfileMediaLocalState: Codable {
    var version = 1
    var userID: String
    var origin: String
    var assets: [String: ProfileMediaAssetState] = [:]
}

enum ProfileMediaError: LocalizedError {
    case invalidResponse, unavailable, changedAccount, rateLimited
    var errorDescription: String? {
        switch self {
        case .invalidResponse: "TACTIX Meridian couldn't verify the profile update. Your existing picture and banner have been kept."
        case .unavailable: "Profile sync is unavailable. Changes are saved here and will retry."
        case .changedAccount: "Sign in to TACTIX Meridian to sync your profile."
        case .rateLimited: "Profile sync is busy. Your changes will retry shortly."
        }
    }
}

enum ProfileMediaDigest {
    static func of(_ data: Data?) -> String? {
        data.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}
