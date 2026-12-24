import Foundation
import Observation
import ChromiumBridge

enum SearchProvider: String, CaseIterable, Codable, Identifiable {
    case google = "Google", duckDuckGo = "DuckDuckGo"
    var id: String { rawValue }
    func url(for query: String) -> URL {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duckDuckGo: base = "https://duckduckgo.com/"
        }
        var components = URLComponents(string: base)!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        // A literal plus is otherwise interpreted as a space by form-style search parsers.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }
}

enum AddressResolver {
    static func directURL(_ value: String) -> URL? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains(where: \.isWhitespace) else { return nil }
        if input.contains("://") {
            guard let url = URL(string: input), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
            return url
        }
        // URL(string:) treats localhost:8080 as a custom scheme, so infer the
        // authority before considering scheme-less host:port addresses.
        guard let components = URLComponents(string: "https://" + input),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              host.contains(".") || host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("[") else { return nil }
        let local = host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "[::1]"
        return URL(string: (local ? "http://" : "https://") + input)
    }
    static func resolve(_ value: String, provider: SearchProvider) -> URL? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        return directURL(input) ?? provider.url(for: input)
    }
    static func display(_ value: String) -> String {
        guard let url = URL(string: value), let host = url.host else { return value }
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) + (url.path == "/" ? "" : url.path)
    }
}

struct SavedTab: Codable {
    var id: UUID
    var url: String
    var title: String
    var isPinned: Bool
}

@MainActor @Observable final class BrowserTab: Identifiable {
    let id: UUID
    var url: String
    var title: String
    var isPinned: Bool
    var isMuted = false
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var progress = 0.0
    var error: String?
    enum EngineConnection { case connected, interrupted, restarting }
    var engineConnection: EngineConnection = .connected
    var findCount = 0
    var activeMatch = 0
    var isSleeping = false
    var sleepingSince: Date?
    var lastActiveAt: Date
    var resourceProtectionReason: String?
    var isCheckingSleep = false
    var engineGeneration = UUID()
    @ObservationIgnored var lifecycleRevision: UInt64 = 0
    @ObservationIgnored var zoomBeforeSleep = 0.0
    @ObservationIgnored var webView: NCChromiumView?
    // Internal surfaces have no navigable URL and are never loaded via a site request.
    enum InternalPage: String {
        case dot = "Dot"
        case settings = "Settings"
        case extensions = "Extensions"
        case whiteboard = "Whiteboard"
        case corkboard = "Corkboard"
        case mindMap = "Mind Map"
        case notebook = "Notebook"
        case clipboard = "Clipboard History"
        case smartHistory = "Smart History"

        var symbol: String {
            switch self {
            case .dot: "circle.hexagongrid.fill"
            case .settings: "gearshape"
            case .extensions: "puzzlepiece.extension"
            case .whiteboard: "pencil.and.scribble"
            case .corkboard: "pin"
            case .mindMap: "point.3.connected.trianglepath.dotted"
            case .notebook: "book.closed"
            case .clipboard: "list.clipboard"
            case .smartHistory: "clock.arrow.circlepath"
            }
        }
    }
    var internalPage: InternalPage?
    var isExtensions: Bool { internalPage == .extensions }
    var isWhiteboard: Bool { internalPage == .whiteboard }
    var isHome: Bool { url.isEmpty && internalPage == nil }
    var isWebsite: Bool { !url.isEmpty && internalPage == nil }
    var tabSymbol: String {
        if let internalPage { return internalPage.symbol }
        if isSleeping { return "leaf" }
        return isPinned ? "pin.fill" : isHome ? "safari" : "globe"
    }
    var host: String { URL(string: url)?.host ?? "" }
    init(id: UUID = UUID(), url: String = "", title: String = "New Tab", isPinned: Bool = false, lastActiveAt: Date = Date()) {
        self.id = id; self.url = url; self.title = title; self.isPinned = isPinned
        self.lastActiveAt = lastActiveAt
    }
    var saved: SavedTab { SavedTab(id: id, url: url, title: title, isPinned: isPinned) }
    func toggleMute() { isMuted.toggle(); webView?.audioMuted = isMuted }
}

struct LibraryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var date = Date()
    var host: String { URL(string: url)?.host ?? url }
}

struct BrowserSession: Codable {
    var tabs: [SavedTab]
    var selection: UUID?
}

enum LibrarySection: String, CaseIterable, Identifiable {
    case tabs = "Tabs", bookmarks = "Bookmarks", history = "History"
    var id: Self { self }
    var icon: String {
        switch self { case .tabs: "square.on.square"; case .bookmarks: "bookmark"; case .history: "clock" }
    }
}

struct DownloadItem: Identifiable, Equatable {
    var id: Int
    var name: String
    var path: String
    var percent: Int
    var complete: Bool
    var canceled: Bool
    var sourceTabID: UUID? = nil
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = -1
    var bytesPerSecond: Int64 = 0
    var interrupted = false
    var paused = false
    var active: Bool { !complete && !canceled && !interrupted }
    var progress: Double? {
        if complete { return 1 }
        if totalBytes > 0 { return min(1, max(0, Double(receivedBytes) / Double(totalBytes))) }
        return percent < 0 ? nil : Double(min(100, percent)) / 100
    }
    var fileURL: URL? {
        guard complete, !canceled, !interrupted, path.hasPrefix("/"), path != "/" else { return nil }
        return URL(fileURLWithPath: path)
    }
}

struct WritingRequest: Identifiable {
    let id = UUID()
    var tabID: UUID
    var url: String
    var text: String
    var editable: Bool
    var kind: String
}
