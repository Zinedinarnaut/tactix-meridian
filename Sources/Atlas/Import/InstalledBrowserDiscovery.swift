#if os(macOS)
import CryptoKit
import Foundation

enum InstalledBrowserEngine: String, Hashable, Sendable { case chromium, safari, firefox }

struct InstalledBrowserImportSource: Identifiable, Hashable, Sendable {
    let browserName: String
    let profileName: String
    let engine: InstalledBrowserEngine
    let directory: URL
    var applicationURL: URL?
    var bookmarksFile: URL?
    var historyFile: URL?
    var availableKinds: Set<BrowserImportKind> = [.bookmarks, .history]
    var id: String {
        SHA256.hash(data: Data((engine.rawValue + "/" + directory.standardizedFileURL.path).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var label: String { browserName + " · " + profileName }
    var bookmarksURL: URL {
        bookmarksFile ?? directory.appendingPathComponent(engine == .chromium ? "Bookmarks" : engine == .safari ? "Bookmarks.plist" : "places.sqlite")
    }
    var historyURL: URL { historyFile ?? directory.appendingPathComponent(engine == .chromium ? "History" : engine == .safari ? "History.db" : "places.sqlite") }
}

struct InstalledBrowserDiscoveryResult: Sendable {
    var sources: [InstalledBrowserImportSource]
    var warnings: [String]
}

enum InstalledBrowserDiscovery {
    static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         applications: [URL]? = nil) async -> InstalledBrowserDiscoveryResult {
        await Task.detached(priority: .utility) {
            discoverSynchronously(home: home, applications: applications ?? [URL(fileURLWithPath: "/Applications"),
                URL(fileURLWithPath: "/System/Applications"), home.appendingPathComponent("Applications")])
        }.value
    }
    static func discoverSynchronously(home: URL, applications: [URL]) -> InstalledBrowserDiscoveryResult {
        let files = FileManager.default
        let support = home.appendingPathComponent("Library/Application Support")
        let candidates: [(String, String, String)] = [
            ("Google Chrome", "Google/Chrome", "Google Chrome.app"), ("Google Chrome Canary", "Google/Chrome Canary", "Google Chrome Canary.app"),
            ("Chromium", "Chromium", "Chromium.app"), ("Microsoft Edge", "Microsoft Edge", "Microsoft Edge.app"),
            ("Brave", "BraveSoftware/Brave-Browser", "Brave Browser.app"), ("Vivaldi", "Vivaldi", "Vivaldi.app"),
            ("Opera", "com.operasoftware.Opera", "Opera.app"), ("Opera GX", "com.operasoftware.OperaGX", "Opera GX.app"),
            ("Arc", "Arc/User Data", "Arc.app"), ("Dia", "Dia/User Data", "Dia.app")]
        var sources: [InstalledBrowserImportSource] = [], warnings: [String] = []
        func app(_ name: String) -> URL? { applications.map { $0.appendingPathComponent(name) }.first { files.fileExists(atPath: $0.path) } }
        func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }
        for (name, location, appName) in candidates {
            let directory = support.appendingPathComponent(location), application = app(appName)
            guard exists(directory) || application != nil else { continue }
            var metadata: [String: String] = [:]
            let localState = directory.appendingPathComponent("Local State")
            if let data = smallData(localState, maximumBytes: 4 * 1_024 * 1_024),
               let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let profile = value["profile"] as? [String: Any], let cache = profile["info_cache"] as? [String: [String: Any]] {
                for (id, value) in cache where safeProfileComponent(id) {
                    if let title = value["name"] as? String, !title.isEmpty, title.count <= 200 { metadata[id] = title }
                }
            }
            let children = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            var profiles = children.filter { url in
                (url.lastPathComponent == "Default" || url.lastPathComponent.hasPrefix("Profile ") || metadata[url.lastPathComponent] != nil) &&
                    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if exists(directory.appendingPathComponent("Bookmarks")) || exists(directory.appendingPathComponent("History")) { profiles.insert(directory, at: 0) }
            if profiles.isEmpty, application != nil { profiles = [directory.appendingPathComponent("Default")] }
            for profile in profiles {
                sources.append(.init(browserName: name, profileName: metadata[profile.lastPathComponent] ?? (profile == directory ? "Default" : profile.lastPathComponent),
                    engine: .chromium, directory: profile, applicationURL: application))
            }
        }
        for (name, relative, appName) in [("Safari", "Library/Safari", "Safari.app"), ("Safari Technology Preview", "Library/SafariTechnologyPreview", "Safari Technology Preview.app")] {
            let directory = home.appendingPathComponent(relative), application = app(appName)
            guard exists(directory) || application != nil else { continue }
            sources.append(.init(browserName: name, profileName: "Default", engine: .safari, directory: directory, applicationURL: application))
            let profilesDirectory = directory.appendingPathComponent("Profiles")
            if let children = try? files.contentsOfDirectory(at: profilesDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                var foundNamedProfile = false
                for profile in children where (try? profile.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    sources.append(.init(browserName: name, profileName: "Profile " + String(profile.lastPathComponent.prefix(8)), engine: .safari,
                        directory: profile, applicationURL: application, availableKinds: [.history]))
                    foundNamedProfile = true
                }
                if foundNamedProfile { warnings.append(name + " named profiles import history only. Choose Default to import shared Safari bookmarks.") }
            }
        }
        let firefox = support.appendingPathComponent("Firefox"), firefoxApp = app("Firefox.app")
        if exists(firefox) || firefoxApp != nil {
            var known = Set<String>()
            let ini = firefox.appendingPathComponent("profiles.ini")
            if let data = smallData(ini, maximumBytes: 1_024 * 1_024), let text = String(data: data, encoding: .utf8) {
                for section in profileINI(text) {
                    guard let path = section["Path"], !path.isEmpty, !path.contains("\0") else { continue }
                    let directory: URL
                    if section["IsRelative"] == "0" { guard path.hasPrefix("/") else { continue }; directory = URL(fileURLWithPath: path) }
                    else {
                        directory = firefox.appendingPathComponent(path).standardizedFileURL
                        guard directory.path.hasPrefix(firefox.standardizedFileURL.path + "/") else { continue }
                    }
                    guard known.insert(directory.path).inserted else { continue }
                    sources.append(.init(browserName: "Firefox", profileName: String((section["Name"] ?? directory.lastPathComponent).prefix(200)),
                        engine: .firefox, directory: directory, applicationURL: firefoxApp))
                }
            }
            let profiles = firefox.appendingPathComponent("Profiles")
            if let children = try? files.contentsOfDirectory(at: profiles, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for directory in children where (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && known.insert(directory.path).inserted {
                    sources.append(.init(browserName: "Firefox", profileName: directory.lastPathComponent, engine: .firefox, directory: directory, applicationURL: firefoxApp))
                }
            }
            if known.isEmpty, firefoxApp != nil { warnings.append("Firefox is installed but no saved profile was found.") }
        }
        var unique = Set<String>()
        sources = sources.filter { unique.insert($0.id).inserted }.sorted {
            $0.browserName == $1.browserName ? $0.profileName.localizedStandardCompare($1.profileName) == .orderedAscending : $0.browserName < $1.browserName
        }
        return .init(sources: sources, warnings: warnings)
    }
    private static func safeProfileComponent(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && !value.contains("/") && !value.contains("\\") && value != "." && value != ".."
    }
    private static func smallData(_ url: URL, maximumBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes + 1), data.count <= maximumBytes else { return nil }
        return data
    }
    private static func profileINI(_ text: String) -> [[String: String]] {
        var sections: [[String: String]] = [], current: [String: String]?, seen = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                if let current { sections.append(current) }
                current = line.hasPrefix("[Profile") ? [:] : nil
                seen += 1; if seen > 256 { break }
            } else if current != nil, let equal = line.firstIndex(of: "=") {
                let key = String(line[..<equal]), value = String(line[line.index(after: equal)...])
                if ["Name", "Path", "IsRelative"].contains(key), value.count <= 4_096 { current?[key] = value }
            }
        }
        if let current { sections.append(current) }
        return sections
    }
}
#endif
