#if os(macOS)
import AppKit
import Foundation

enum BrowserExportSource: String, CaseIterable, Identifiable {
    case safari = "Safari", chrome = "Chrome", edge = "Edge", brave = "Brave", firefox = "Firefox"
    var id: Self { self }
    var bundleID: String {
        switch self {
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        case .brave: "com.brave.Browser"
        case .firefox: "org.mozilla.firefox"
        }
    }
    var instructions: String {
        switch self {
        case .safari: "In Safari, choose File → Export Browsing Data to File. Select Bookmarks and History. Expand the downloaded ZIP in Finder, then choose Bookmarks.html and any History JSON files here."
        case .chrome: "In Chrome's Bookmark Manager, open the menu and choose Export bookmarks. For history, download your Chrome data using Google Takeout, expand the archive, and choose its browser history JSON file."
        case .edge: "Open Edge Favorites, then its menu → Export favorites. Choose the saved HTML here. History can be added from a compatible history CSV or Safari-format history JSON export."
        case .brave: "In Brave, open Bookmarks → Bookmarks Manager, then its menu → Export. Choose the HTML here. Compatible history CSV or Safari-format history JSON exports are also supported."
        case .firefox: "In Firefox, open Bookmarks → Manage Bookmarks → Import and Backup → Export Bookmarks to HTML. Choose that file here. Firefox JSON/JSONLZ4 backups are not bookmark HTML exports."
        }
    }
    var helpURL: URL {
        switch self {
        case .safari: URL(string: "https://support.apple.com/guide/safari/export-browsing-data-ibrwebf10132/mac")!
        case .chrome: URL(string: "https://support.google.com/chrome/answer/10248834")!
        case .edge: URL(string: "https://www.microsoft.com/en-us/edge/learning-center/how-to-organize-sync-bookmarks-across-browsers")!
        case .brave: URL(string: "https://support.brave.app/hc/en-us/articles/360019782291-How-do-I-import-or-export-browsing-data")!
        case .firefox: URL(string: "https://support.mozilla.org/en-US/kb/export-firefox-bookmarks-to-backup-or-transfer")!
        }
    }
    @MainActor var installedApplication: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
}
#endif
