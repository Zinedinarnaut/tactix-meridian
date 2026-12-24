#if os(macOS)
import SwiftUI

struct MacCheckForUpdatesButton: View {
    var updates = MacUpdateStore.shared
    var body: some View {
        Button("Check for Updates…") { updates.checkForUpdates() }
            .disabled(!updates.canCheckForUpdates)
    }
}

struct MacUpdatesSettingsSection: View {
    var updates = MacUpdateStore.shared
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development" }
    var body: some View {
        SettingsSection("Updates", subtitle: "Keep TACTIX Meridian and its browser engine up to date.") {
            SettingsRow("Installed version", detail: updates.configurationError ?? updates.status) {
                HStack(spacing: 10) {
                    if updates.checking { ProgressView().controlSize(.small) }
                    Text(version).font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .buttonStyle(SettingsActionButtonStyle()).disabled(!updates.canCheckForUpdates)
                }
            }
            Divider().padding(.horizontal, 14)
            SettingsToggle("Check for updates automatically", detail: "Check daily for signed releases.", isOn: Binding(
                get: { updates.automaticallyChecksForUpdates }, set: { updates.setAutomaticChecks($0) }))
                .disabled(updates.configurationError != nil)
            if let date = updates.lastCheck {
                SettingsRow("Last checked") { Text(date, style: .relative).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
        }
    }
}
#endif
