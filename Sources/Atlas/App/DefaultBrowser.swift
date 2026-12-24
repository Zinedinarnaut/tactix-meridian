import AppKit
import SwiftUI

@MainActor
struct DefaultBrowser {
    var application = Bundle.main.bundleURL
    var handler: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    var request: (URL, String) async throws -> Void = { app, scheme in
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
    }

    // Ask Launch Services which copy would actually receive an incoming link.
    // These URLs are used for local lookups only.
    private func handles(_ scheme: String) -> Bool {
        guard let url = URL(string: "\(scheme)://example.invalid/"), let current = handler(url) else { return false }
        return current.standardizedFileURL.resolvingSymlinksInPath().path ==
            application.standardizedFileURL.resolvingSymlinksInPath().path
    }

    var isDefault: Bool { handles("https") && handles("http") }

    func requestDefault() async throws {
        // macOS can update both schemes in one confirmation. Recheck before
        // asking for the other, and stop if the user declined the first.
        for scheme in ["https", "http"] where !handles(scheme) {
            try await request(application, scheme)
            guard handles(scheme) else { return }
        }
    }
}

struct DefaultBrowserSettings: View {
    private let browser = DefaultBrowser()
    @State private var isDefault = false
    @State private var requesting = false
    @State private var showInstructions = false

    var body: some View {
        SettingsSection("Default browser") {
            SettingsRow(isDefault ? "TACTIX Meridian is your default browser" : "Open web links in TACTIX Meridian") {
                if isDefault {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button(requesting ? "Waiting for macOS…" : "Make Default") {
                        requesting = true
                        showInstructions = false
                        Task {
                            // A completed request may leave the existing choice in place.
                            try? await browser.requestDefault()
                            isDefault = browser.isDefault
                            showInstructions = !isDefault
                            requesting = false
                        }
                    }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(requesting)
                }
            }
            if showInstructions && !isDefault {
                SettingsNote("You can also choose TACTIX Meridian in System Settings → Desktop & Dock → Default web browser.", icon: "info.circle")
            }
        }
        .onAppear { isDefault = browser.isDefault }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefault = browser.isDefault
        }
    }
}
