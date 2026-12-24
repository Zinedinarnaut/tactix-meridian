import Foundation
import ChromiumBridge

enum ResourceSaverPreferences {
    static let enabledKey = "ctOS.resourceSaver.enabled"
    static let inactiveMinutesKey = "ctOS.resourceSaver.inactiveMinutes"
    static let defaultMinutes = 15
    static let supportedMinutes = [5, 15, 30, 60]
    static func isEnabled(in defaults: UserDefaults) -> Bool { defaults.object(forKey: enabledKey) as? Bool ?? true }
    static func inactivityInterval(in defaults: UserDefaults) -> TimeInterval {
        let minutes = defaults.object(forKey: inactiveMinutesKey) as? Int ?? defaultMinutes
        return TimeInterval((supportedMinutes.contains(minutes) ? minutes : defaultMinutes) * 60)
    }
}

/// Contains activity flags only. Form contents and page text never cross this
/// boundary. Missing or malformed flags cannot grant permission to discard.
struct TabResourceSnapshot: Sendable {
    var known: Bool
    var playingMedia: Bool
    var unsavedForm: Bool
    var editable: Bool
    var capturedMedia: Bool
    var downloading: Bool
    var webAudio: Bool
    var token: String
    var url: String

    static let unknown = TabResourceSnapshot(known: false, playingMedia: false, unsavedForm: false,
        editable: false, capturedMedia: false, downloading: false, webAudio: false, token: "", url: "")

    init(known: Bool, playingMedia: Bool = false, unsavedForm: Bool = false, editable: Bool = false,
         capturedMedia: Bool = false, downloading: Bool = false, webAudio: Bool = false,
         token: String = "", url: String = "") {
        self.known = known; self.playingMedia = playingMedia; self.unsavedForm = unsavedForm
        self.editable = editable; self.capturedMedia = capturedMedia; self.downloading = downloading
        self.webAudio = webAudio; self.token = token; self.url = url
    }
    init(_ value: [String: Any]) {
        let keys = ["known", "playingMedia", "unsavedForm", "editable", "capturedMedia", "downloading", "webAudio"]
        guard keys.allSatisfy({ value[$0] is Bool }), let token = value["token"] as? String,
              let url = value["url"] as? String else { self = .unknown; return }
        self.init(known: value["known"] as? Bool ?? false,
            playingMedia: value["playingMedia"] as? Bool ?? true,
            unsavedForm: value["unsavedForm"] as? Bool ?? true,
            editable: value["editable"] as? Bool ?? true,
            capturedMedia: value["capturedMedia"] as? Bool ?? true,
            downloading: value["downloading"] as? Bool ?? true,
            webAudio: value["webAudio"] as? Bool ?? true, token: token, url: url)
    }
    var protectionReason: String? {
        if !known || token.isEmpty { return "This page's activity could not be checked." }
        if capturedMedia { return "Camera, microphone or screen sharing is active." }
        if downloading { return "A download is in progress." }
        if playingMedia || webAudio { return "Audio or video is active." }
        if unsavedForm { return "This tab has unsaved input." }
        if editable { return "This tab contains an active editor." }
        return nil
    }
}

@MainActor
struct ResourceSaverEngine {
    var inspect: @MainActor (NCChromiumView) async -> TabResourceSnapshot
    var close: @MainActor (NCChromiumView, String, @escaping @MainActor () -> Bool) async -> Bool
    var makeView: @MainActor (Bool) -> NCChromiumView

    static var chromium: Self {
        chromium(profileIdentifier: "")
    }
    static func chromium(profileIdentifier: String) -> Self {
        Self(inspect: { view in
            await withCheckedContinuation { continuation in
                view.inspectResourceSafety { value, error in
                    continuation.resume(returning: error == nil ? TabResourceSnapshot(value) : .unknown)
                }
            }
        }, close: { view, token, eligibility in
            await withCheckedContinuation { continuation in
                view.requestResourceSleep(token, ifStillEligible: eligibility) { closed in continuation.resume(returning: closed) }
            }
        }, makeView: { isPrivate in
            ChromiumProfileEngine.makeView(profileIdentifier: profileIdentifier, isPrivate: isPrivate)
        })
    }
}
