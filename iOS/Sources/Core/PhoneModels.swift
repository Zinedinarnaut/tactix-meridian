import Foundation
import Observation
import WebKit

enum PhoneSearchProvider: String, CaseIterable, Identifiable {
    case google = "Google", duckDuckGo = "DuckDuckGo"
    var id: String { rawValue }
    func url(for text: String) -> URL? {
        var parts = URLComponents(string: self == .google ? "https://www.google.com/search" : "https://duckduckgo.com/")
        parts?.queryItems = [URLQueryItem(name: "q", value: text)]
        let encoded = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = encoded
        return parts?.url
    }
}
enum PhoneAddressResolver {
    static func directURL(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains(where: \.isWhitespace) {
            if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil { return url }
            if !text.contains("://"), let parts = URLComponents(string: "https://" + text),
               let host = parts.host, host.contains("."), parts.user == nil, parts.password == nil { return parts.url }
        }
        return nil
    }
    static func resolve(_ text: String, provider: PhoneSearchProvider? = nil) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return directURL(value) ?? (provider ?? PhoneBrowserPreferences(defaults: .standard).searchProvider).url(for: value)
    }
}
typealias SearchProvider = PhoneSearchProvider
typealias AddressResolver = PhoneAddressResolver
enum PhoneResourceSaverPreferences {
    static let enabledKey = "ctOS.resourceSaver.enabled"
    static let inactiveMinutesKey = "ctOS.resourceSaver.inactiveMinutes"
    static let minuteOptions = [5, 15, 30, 60]
    static let defaultMinutes = 15
}
struct PhoneBrowserPreferences {
    let defaults: UserDefaults
    var searchProvider: PhoneSearchProvider { PhoneSearchProvider(rawValue: defaults.string(forKey: "searchProvider") ?? "") ?? .google }
    var restoreTabs: Bool { defaults.object(forKey: "restoreTabs") as? Bool ?? true }
    var resourceSaverEnabled: Bool { defaults.object(forKey: PhoneResourceSaverPreferences.enabledKey) as? Bool ?? true }
    var inactiveMinutes: Int {
        let value = defaults.integer(forKey: PhoneResourceSaverPreferences.inactiveMinutesKey)
        return PhoneResourceSaverPreferences.minuteOptions.contains(value) ? value : PhoneResourceSaverPreferences.defaultMinutes
    }
}
struct PhoneLibraryEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var date = Date()
    var host: String { URL(string: url)?.host ?? url }
}
struct PhoneSavedTab: Codable {
    var id: UUID
    var title: String
    var url: String
    var isPinned: Bool
    var scrollX: Double = 0
    var scrollY: Double = 0
    var requestsDesktopSite: Bool? = nil
}
struct PhoneBrowserSession: Codable { var tabs: [PhoneSavedTab]; var selection: UUID? }

/// The default container belongs only to the original profile. Each other
/// profile keeps a stable persistent WebKit identifier and its own RAM-only
/// private container, which can be discarded without touching another one.
@MainActor final class PhoneWebsiteDataStores {
    let regular: WKWebsiteDataStore
    private(set) var privateBrowsing: WKWebsiteDataStore = .nonPersistent()
    init(profileID: UUID?) { regular = profileID.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default() }
    func resetPrivateBrowsing() { privateBrowsing = .nonPersistent() }
}

@MainActor @Observable final class PhoneBrowserTab: Identifiable {
    let id: UUID
    var title: String
    var url: String
    var isPinned: Bool
    var isLoading = false
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false
    var error: String?
    var isSleeping = false
    var requestsDesktopSite = false
    var isHome: Bool { url.isEmpty }
    var host: String { URL(string: url)?.host ?? "" }
    @ObservationIgnored var webView: WKWebView?
    @ObservationIgnored var bridge: PhoneWebCoordinator?
    @ObservationIgnored var interactionState: Any?
    @ObservationIgnored var scroll = CGPoint.zero
    @ObservationIgnored var lastUsed = Date()
    @ObservationIgnored var lastNavigationWasSafeGET = true
    @ObservationIgnored var navigationGeneration = UUID()
    init(id: UUID = UUID(), title: String = "New Tab", url: String = "", isPinned: Bool = false) {
        self.id = id; self.title = title; self.url = url; self.isPinned = isPinned
    }
    var saved: PhoneSavedTab { .init(id: id, title: title, url: url, isPinned: isPinned, scrollX: scroll.x, scrollY: scroll.y, requestsDesktopSite: requestsDesktopSite) }
}

struct PhoneTabResourceState: Sendable {
    var isSelected = false, isPrivate = false, isPinned = false, isLoading = false
    var hasMedia = false, hasCapture = false, hasDirtyForm = false, known = false, safeGET = false
    var canSleep: Bool { known && safeGET && !isSelected && !isPrivate && !isPinned && !isLoading && !hasMedia && !hasCapture && !hasDirtyForm }
}

enum PhonePageActionPolicy {
    static func canChangeLayout(isLoading: Bool, safeGET: Bool, dirty: Bool, known: Bool) -> Bool {
        !isLoading && safeGET && !dirty && known
    }
}

@MainActor enum PhoneTabSearch {
    static func filter(_ tabs: [PhoneBrowserTab], query: String) -> [PhoneBrowserTab] {
        let terms = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return tabs }
        return tabs.filter { tab in
            let text = (tab.title + " " + tab.url).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return terms.allSatisfy(text.contains)
        }
    }
}

/// A late navigation/validation completion belongs to its original pull, never the next one.
@MainActor final class PhoneRefreshSession {
    private var current: UUID?
    func begin() -> UUID? {
        guard current == nil else { return nil }
        let token = UUID(); current = token; return token
    }
    func contains(_ token: UUID) -> Bool { current == token }
    @discardableResult func finish(_ token: UUID) -> Bool {
        guard current == token else { return false }
        current = nil; return true
    }
    func cancel() { current = nil }
}
