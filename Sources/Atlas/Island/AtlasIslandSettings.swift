import SwiftUI

struct IslandOptions: DynamicProperty {
    @AppStorage("Atlas.island.enabled") var enabled = true
    @AppStorage("Atlas.island.hover") var hover = true
    @AppStorage("Atlas.island.delay") var delay = 280
    @AppStorage("Atlas.island.activitiesOnly") var activitiesOnly = false
    @AppStorage("Atlas.island.focus") var focus = true
    @AppStorage("Atlas.island.downloads") var downloads = true
    @AppStorage("Atlas.island.assistant") var assistant = true
}

struct AtlasIslandSettings: View {
    private var options = IslandOptions()
    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            SettingsSection("Display") {
                SettingsToggle("Show the Island", detail: "While a regular browser window is active, use the camera area for shortcuts and live activity. Other displays use the tab bar.", isOn: options.$enabled)
                Divider().padding(.horizontal, 14)
                SettingsToggle("Only during live activity", detail: "Keep the island hidden until an activity starts.", isOn: options.$activitiesOnly)
                    .disabled(!options.enabled)
            }
            if options.enabled {
                SettingsSection("Interaction") {
                    SettingsToggle("Expand on hover", detail: "Hover by the camera or click either side. Move away to close.", isOn: options.$hover)
                    if options.hover {
                        Divider().padding(.horizontal, 14)
                        SettingsRow("Hover delay") {
                            SettingsChoicePicker(title: "Hover delay", selection: options.$delay, choices: [
                                .init("Short", value: 100), .init("Medium", value: 280), .init("Long", value: 600)
                            ])
                        }
                    }
                }
                SettingsSection("Live activities", subtitle: "Choose what appears when the island is closed.") {
                    SettingsToggle("Focus timer", detail: "Show the countdown, pause and resume.", isOn: options.$focus)
                    Divider().padding(.horizontal, 14)
                    SettingsToggle("Downloads", detail: "Show progress without file names.", isOn: options.$downloads)
                    Divider().padding(.horizontal, 14)
                    SettingsToggle("Dot", detail: "Show when your assistant is working on a reply.", isOn: options.$assistant)
                }
            }
        }
    }
}
