import CryptoKit
import Foundation

extension Notification.Name { static let atlasLibraryChanged = Notification.Name("Atlas.LibraryChanged") }

enum BrowserSyncKind: String, Codable, Sendable { case bookmark, history, tab }
struct BrowserSyncPayload: Codable, Hashable, Sendable {
    var title: String
    var url: String
    var visitedAt: String?
    var isPinned: Bool?
    var scrollX: Double?
    var scrollY: Double?
    var date: Date { BrowserSyncWire.date(visitedAt) ?? .distantPast }
    func validate() throws {
        guard title.unicodeScalars.count <= 1024, url.utf8.count <= 8192,
              BrowserSyncWire.canonicalURL(url) != nil,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              visitedAt == nil || BrowserSyncWire.date(visitedAt) != nil,
              scrollX.map({ $0.isFinite && $0 >= 0 && $0 <= 100_000_000 }) ?? true,
              scrollY.map({ $0.isFinite && $0 >= 0 && $0 <= 100_000_000 }) ?? true else { throw BrowserSyncError.invalidResponse }
    }
}
struct BrowserSyncDevice: Codable, Sendable {
    var id: UUID
    var name: String
    var platform: String
    var lastSeenAt: String?
}
struct BrowserSyncMutation: Codable, Sendable {
    var id: UUID
    var kind: BrowserSyncKind
    var baseRevision: Int64
    var deleted: Bool
    var payload: BrowserSyncPayload?
    var key: String { BrowserSyncWire.key(kind, id) }
}
struct BrowserSyncRequest: Codable, Sendable {
    var version = 1
    var device: BrowserSyncDevice
    var cursor: Int64
    var mutations: [BrowserSyncMutation]
}
struct BrowserSyncRecord: Codable, Sendable {
    var id: UUID
    var kind: BrowserSyncKind
    var deviceId: UUID
    var revision: Int64
    var deleted: Bool
    var payload: BrowserSyncPayload?
    var updatedAt: String
    var key: String { BrowserSyncWire.key(kind, id) }
}
struct BrowserSyncAcknowledgement: Codable, Sendable { var id: UUID; var kind: BrowserSyncKind; var revision: Int64 }
struct BrowserSyncConflict: Codable, Sendable { var id: UUID; var kind: BrowserSyncKind; var current: BrowserSyncRecord? }
struct BrowserSyncResponse: Codable, Sendable {
    var version: Int
    var cursor: Int64
    var changes: [BrowserSyncRecord]
    var acknowledged: [BrowserSyncAcknowledgement]
    var conflicts: [BrowserSyncConflict]
    var devices: [BrowserSyncDevice]
    var hasMore: Bool
}
struct BrowserSyncSnapshot: Sendable {
    var deletedKeys: Set<String> = []
    var values: [String: BrowserSyncPayload] = [:]
    var kinds: [String: BrowserSyncKind] = [:]
    var ids: [String: UUID] = [:]
    mutating func add(_ kind: BrowserSyncKind, payload: BrowserSyncPayload, id: UUID? = nil) {
        guard let url = BrowserSyncWire.canonicalURL(payload.url) else { return }
        var payload = payload; payload.url = url
        payload.title = String(payload.title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(1024))
        guard (try? payload.validate()) != nil else { return }
        let id = id ?? BrowserSyncWire.siteID(kind, url: url)
        let key = BrowserSyncWire.key(kind, id)
        if kind == .history, let previous = values[key], previous.date > payload.date { return }
        values[key] = payload; kinds[key] = kind; ids[key] = id
    }
}
struct BrowserRemoteTab: Identifiable, Hashable {
    var id: UUID
    var title: String
    var url: String
    var deviceName: String
    var updatedAt: Date
}
struct BrowserSyncPending: Codable {
    var request: BrowserSyncRequest
    var captured: [String: BrowserSyncPayload]
}
struct BrowserSyncLocalState: Codable {
    var version = 1
    var userID: String
    var deviceID: UUID
    var cursor: Int64 = 0
    var records: [String: BrowserSyncRecord] = [:]
    var observed: [String: BrowserSyncPayload] = [:]
    var devices: [BrowserSyncDevice] = []
    var pending: BrowserSyncPending?
    var lastSynced: Date?
}
enum BrowserSyncError: LocalizedError {
    case invalidResponse, unavailable, rateLimited, profileMismatch
    var errorDescription: String? {
        switch self {
        case .invalidResponse: "TACTIX Meridian couldn't verify the sync response. Your saved data is unchanged."
        case .unavailable: "Sync is unavailable. Changes stay on this device and will retry."
        case .rateLimited: "Sync is busy. Your changes are saved and will retry shortly."
        case .profileMismatch: "This browser's saved data is linked to a different account. Sign in to that account to resume sync."
        }
    }
}
enum BrowserSyncWire {
    private static let dates = BrowserSyncDates()
    static func key(_ kind: BrowserSyncKind, _ id: UUID) -> String { kind.rawValue + ":" + id.uuidString.lowercased() }
    static func canonicalURL(_ value: String) -> String? {
        guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              var parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = scheme; parts.host = host.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        return parts.url?.absoluteString
    }
    static func siteID(_ kind: BrowserSyncKind, url: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(("Atlas.sync.v1/" + kind.rawValue + "/" + (canonicalURL(url) ?? url)).utf8)).prefix(16))
        b[6] = b[6] & 15 | 80; b[8] = b[8] & 63 | 128
        return UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
    static func timestamp(_ date: Date) -> String {
        dates.timestamp(date)
    }
    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return dates.date(value)
    }
}

/// Formatter instances are confined behind this lock; callers never share them.
private final class BrowserSyncDates: @unchecked Sendable {
    private let lock = NSLock()
    private let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private let ordinary = ISO8601DateFormatter()
    func timestamp(_ date: Date) -> String { lock.lock(); defer { lock.unlock() }; return fractional.string(from: date) }
    func date(_ value: String) -> Date? { lock.lock(); defer { lock.unlock() }; return fractional.date(from: value) ?? ordinary.date(from: value) }
}
