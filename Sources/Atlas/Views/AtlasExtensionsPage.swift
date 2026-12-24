import ChromiumBridge
import SwiftUI

/// A trusted Atlas tab. Internet pages have no handle to this interface.
@MainActor struct AtlasExtensionsPage: View {
    let profileIdentifier: String
    @State private var page = ExtensionPageModel()
    @State private var search = ""
    private var matches: [InstalledExtension] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return page.items.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension").font(.system(size: 23, weight: .medium))
                        .foregroundStyle(Color.accentColor).frame(width: 46, height: 46)
                        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Extensions").font(.system(size: 23, weight: .semibold))
                        Text("Manage extensions for this browser profile.").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if page.busy { ProgressView().controlSize(.small) }
                }
                if let error = page.error {
                    HStack {
                        SettingsNote(error, icon: "exclamationmark.triangle")
                        Spacer(minLength: 0)
                        Button("Try again") { page.run { $0.refreshExtensions() } }
                            .buttonStyle(SettingsActionButtonStyle()).disabled(page.busy)
                    }
                }
                if page.ready {
                    VStack(alignment: .leading, spacing: 12) {
                        if page.items.count > 3 || !search.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                TextField("Search extensions", text: $search).textFieldStyle(.plain)
                            }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                        }
                        if matches.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: page.items.isEmpty ? "puzzlepiece" : "magnifyingglass")
                                    .font(.system(size: 26)).foregroundStyle(.secondary)
                                Text(page.items.isEmpty ? "No extensions yet" : "No matching extensions")
                                    .font(.system(size: 15, weight: .medium))
                                if page.items.isEmpty {
                                    Text(page.developerMode ? "Choose Load unpacked to add an extension from a folder." : "Turn on Developer mode below to add a local extension.")
                                        .foregroundStyle(.secondary).font(.system(size: 12)).multilineTextAlignment(.center)
                                }
                            }
                            .padding(30).frame(maxWidth: .infinity)
                            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 14))
                            .overlay { RoundedRectangle(cornerRadius: 14).stroke(AtlasTheme.line) }
                        } else {
                            ForEach(matches) { item in extensionCard(item) }
                        }
                    }
                    SettingsSection("Developer options") {
                        SettingsToggle("Developer mode", detail: "Only load extensions from sources you trust. They may read or change the websites you visit.",
                            isOn: Binding(get: { page.developerMode }, set: { value in page.run { $0.setDeveloperMode(value) } }))
                            .disabled(page.controlled)
                        if page.developerMode {
                            Divider()
                            SettingsRow("Install from a folder", detail: "Select the folder that contains manifest.json.") {
                                Button("Load unpacked…") { page.run { $0.loadUnpacked() } }
                                    .buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(!page.canLoad)
                            }
                        }
                    }
                }
            }
            .disabled(page.busy)
            .padding(.horizontal, 26).padding(.vertical, 42)
            .frame(maxWidth: 740).frame(maxWidth: .infinity)
        }
        .background(AtlasTheme.canvas)
        .background(ExtensionsController(profileIdentifier: profileIdentifier, model: page).frame(width: 0, height: 0))
    }

    private func extensionCard(_ item: InstalledExtension) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    Text(item.version + (item.unpacked ? "  ·  Unpacked" : "")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(item.name, isOn: Binding(get: { item.enabled }, set: { enabled in
                    page.run { $0.setExtensionEnabled(enabled, identifier: item.id) }
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!item.canChange)
            }
            if !item.description.isEmpty {
                Text(item.description).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
            }
            Divider()
            HStack(alignment: .top, spacing: 10) {
                DisclosureGroup("Permissions") {
                    VStack(alignment: .leading, spacing: 5) {
                        if item.permissions.isEmpty { Text("No additional permissions listed.") }
                        ForEach(item.permissions.indices, id: \.self) { index in Text(item.permissions[index]) }
                    }.foregroundStyle(.secondary).padding(.top, 5).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.system(size: 12)).padding(.top, 7)
                Spacer(minLength: 0)
                if item.unpacked && page.developerMode && item.enabled {
                    Button("Reload") { page.run { $0.reloadExtension(item.id) } }
                        .buttonStyle(SettingsActionButtonStyle()).disabled(!item.canChange)
                }
                Button("Remove…") { page.run { $0.removeExtension(item.id) } }
                    .buttonStyle(SettingsActionButtonStyle(destructive: true)).disabled(!item.canChange)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(AtlasTheme.line).allowsHitTesting(false) }
    }
}

private struct InstalledExtension: Decodable, Identifiable {
    let id, name, description, version: String
    let enabled, unpacked, canChange: Bool
    let permissions: [String]
}

@MainActor @Observable private final class ExtensionPageModel {
    @ObservationIgnored weak var host: NCExtensionsView?
    var busy = true
    var ready = false
    var developerMode = false
    var controlled = false
    var canLoad = false
    var items = [InstalledExtension]()
    var error: String?

    func run(_ action: (NCExtensionsView) -> Void) {
        guard let host, !busy else { return }
        busy = true
        error = nil
        action(host)
    }

    func receive(_ snapshot: [String: Any]?, error message: String?) {
        busy = false
        error = message
        guard let snapshot else { ready = false; return }
        guard let raw = snapshot["items"], let data = try? JSONSerialization.data(withJSONObject: raw),
              let decoded = try? JSONDecoder().decode([InstalledExtension].self, from: data) else {
            error = "TACTIX Meridian couldn't read the list of extensions."
            ready = false
            return
        }
        items = decoded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        developerMode = snapshot["inDeveloperMode"] as? Bool ?? false
        controlled = snapshot["developerModeControlled"] as? Bool ?? false
        canLoad = snapshot["canLoadUnpacked"] as? Bool ?? false
        ready = true
    }
}

private struct ExtensionsController: NSViewRepresentable {
    let profileIdentifier: String
    let model: ExtensionPageModel
    func makeNSView(context: Context) -> NCExtensionsView {
        let view = NCExtensionsView(frame: .zero, profileIdentifier: profileIdentifier)
        model.host = view
        view.onUpdate = { [weak model] snapshot, error in model?.receive(snapshot, error: error) }
        return view
    }
    func updateNSView(_ nsView: NCExtensionsView, context: Context) {}
    static func dismantleNSView(_ nsView: NCExtensionsView, coordinator: ()) {
        nsView.onUpdate = nil
        nsView.close()
    }
}
