#if os(macOS)
import AppKit
import ChromiumBridge

/// Only a stable UUID reaches the native engine. An empty identifier deliberately
/// selects the original global Chromium profile; an invalid ID never does.
enum ChromiumProfileEngine {
    static func canonicalIdentifier(_ value: String) -> String? {
        if value.isEmpty { return "" }
        return UUID(uuidString: value)?.uuidString.lowercased()
    }

    @MainActor static func makeView(profileIdentifier: String, isPrivate: Bool) -> NCChromiumView {
        NCChromiumView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700),
            privateBrowsing: isPrivate, profileIdentifier: profileIdentifier)
    }
}
#endif
