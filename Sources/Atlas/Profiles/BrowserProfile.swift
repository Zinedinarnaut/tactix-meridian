import Foundation
import SwiftUI

enum BrowserProfileAccent: String, CaseIterable, Codable, Sendable, Identifiable {
    case mint, blue, purple, rose, orange, graphite
    var id: Self { self }
    var color: Color {
        switch self { case .mint: .mint; case .blue: .blue; case .purple: .purple; case .rose: .pink; case .orange: .orange; case .graphite: .gray }
    }
}

struct BrowserProfile: Identifiable, Codable, Hashable, Sendable {
    static let legacyID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let legacy = BrowserProfile(id: legacyID, name: "Personal", icon: "person.crop.circle", accent: .mint)
    static let allowedIcons = ["person.crop.circle", "briefcase", "house", "graduationcap", "gamecontroller", "sparkles", "heart", "globe"]
    var id: UUID
    var name: String
    var icon: String
    var accent: BrowserProfileAccent
    var isLegacyDefault: Bool { id == Self.legacyID }
    var engineIdentifier: String { isLegacyDefault ? "" : id.uuidString.lowercased() }
    @MainActor var defaults: UserDefaults { BrowserProfileDefaults.store(for: id) }
    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.unicodeScalars.count <= 40,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), Self.allowedIcons.contains(icon),
              id != UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)) else { throw BrowserProfileError.invalidDetails }
    }
}

/// AppStorage observers must share the same observable defaults object, not
/// merely different objects that happen to write the same suite on disk.
@MainActor private enum BrowserProfileDefaults {
    private static var stores: [UUID: UserDefaults] = [:]
    static func store(for id: UUID) -> UserDefaults {
        if id == BrowserProfile.legacyID { return .standard }
        if let existing = stores[id] { return existing }
        #if ATLAS_ISOLATION_TEST
        let prefix = Bundle.main.bundleIdentifier! + ".profile."
        #else
        let prefix = "com.ziz.atlas.profile."
        #endif
        let defaults = UserDefaults(suiteName: prefix + id.uuidString.lowercased())!
        stores[id] = defaults
        return defaults
    }
}

enum BrowserProfileError: LocalizedError {
    case invalidDetails, storageLocked, invalidRegistry, maximumProfiles, missingProfile
    var errorDescription: String? {
        switch self {
        case .invalidDetails: "Choose a profile name of 1–40 characters and one of the available icons."
        case .storageLocked: "Unlock saved data before changing browser profiles."
        case .invalidRegistry: "Your saved profiles couldn't be verified. Existing profile files have been preserved."
        case .maximumProfiles: "You can keep up to 20 browser profiles on this device."
        case .missingProfile: "This browser profile is no longer available."
        }
    }
}
