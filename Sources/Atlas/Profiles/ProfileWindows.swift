#if os(macOS)
import SwiftUI

struct BrowserWindowRequest: Codable, Hashable {
    var profileID: UUID
    var windowID = UUID()
    var initialSettings: SettingsCategory?
    var opensDot: Bool?
    init(profileID: UUID, initialSettings: SettingsCategory? = nil) {
        self.profileID = profileID
        self.initialSettings = initialSettings
    }
}

struct ProfileBrowserWindow: View {
    let profileID: UUID
    var isPrivate = false
    @Binding var initialSettings: SettingsCategory?
    @Binding var opensDot: Bool?
    @State private var resources: BrowserProfileResources?
    @State private var error: String?
    @State private var externalLinks: [URL] = []
    init(profileID: UUID, isPrivate: Bool = false, initialSettings: Binding<SettingsCategory?> = .constant(nil), opensDot: Binding<Bool?> = .constant(nil)) {
        self.profileID = profileID; self.isPrivate = isPrivate
        _initialSettings = initialSettings
        _opensDot = opensDot
        _resources = State(initialValue: profileID == BrowserProfile.legacyID ? .resources(for: .legacy) : nil)
    }
    var body: some View {
        Group {
            if let resources {
                BrowserRootView(resources: resources, isPrivate: isPrivate, externalLinks: $externalLinks, initialSettings: $initialSettings, opensDot: $opensDot)
                    .defaultAppStorage(resources.profile.defaults)
            } else {
                VStack(spacing: 16) {
                    AtlasBrandMark(size: 56)
                    if let error { Text(error).foregroundStyle(.secondary); Button("Retry") { Task { await load() } } }
                    else { ProgressView("Opening your browser profile…") }
                }.frame(minWidth: 860, minHeight: 620)
            }
        }
        .handlesExternalEvents(preferring: [], allowing: isPrivate ? [] : ["*"])
        .onOpenURL { url in
            if !isPrivate { externalLinks.append(url) }
        }
        .task { await load() }
    }
    private func load() async {
        do {
            try await EncryptedVault.shared.unlock()
            BrowserProfileStore.shared.reload()
            guard BrowserProfileStore.shared.isLoaded, let profile = BrowserProfileStore.shared.profile(for: profileID) else { throw BrowserProfileError.missingProfile }
            let scoped = BrowserProfileResources.resources(for: profile)
            try await scoped.unlockLocalData(); resources = scoped
        } catch { self.error = error.localizedDescription }
    }
}

extension BrowserCommandTarget {
    func presentSettings(_ category: SettingsCategory? = nil, from source: BrowserStore?, using openWindow: OpenWindowAction) {
        if let source, !source.isPrivate {
            source.openSettings(category)
            return
        }
        // A private window must never host account details or saved data.
        func profileID(_ store: BrowserStore) -> UUID {
            UUID(uuidString: store.profileIdentifier) ?? BrowserProfile.legacyID
        }
        let id = source.map(profileID) ?? BrowserProfileStore.shared.selectedProfileID
        for window in NSApp.orderedWindows {
            guard let regular = browser(in: window), !regular.isPrivate, profileID(regular) == id else { continue }
            regular.openSettings(category)
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindow(id: "browser", value: BrowserWindowRequest(profileID: id, initialSettings: category ?? .profile))
    }
}

struct BrowserProfilesPage: View {
    var resources: BrowserProfileResources
    @State private var registry = BrowserProfileStore.shared
    @State private var editing: BrowserProfile?
    @State private var creating = false
    @State private var error: String?
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        SettingsSection("Browser profiles", subtitle: "Separate website sign-ins, tabs, saved browsing and accounts.") {
            ForEach(registry.profiles) { profile in
                HStack(spacing: 12) {
                    Image(systemName: profile.icon).font(.system(size: 20)).foregroundStyle(profile.accent.color)
                        .frame(width: 36, height: 36).background(profile.accent.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name).font(.system(size: 13, weight: .medium))
                        Text(profile.id == resources.profileID ? "This window" : "Opens in its own window").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { editing = profile }.buttonStyle(SettingsActionButtonStyle())
                    if profile.id != resources.profileID {
                        Button("Open") { open(profile) }.buttonStyle(SettingsActionButtonStyle())
                    }
                }.padding(14)
                Divider().padding(.horizontal, 14)
            }
            HStack {
                Button("Add browser profile", systemImage: "plus") { creating = true }.buttonStyle(SettingsActionButtonStyle())
                Spacer()
            }.padding(14)
            if let error { SettingsNote(error, icon: "exclamationmark.circle") }
            SettingsNote("Each profile has its own sharing preferences. Website sign-ins stay on this device.", icon: "lock.shield")
        }
        .sheet(item: $editing) { profile in BrowserProfileEditor(profile: profile, registry: registry) { _ in editing = nil } }
        .sheet(isPresented: $creating) { BrowserProfileEditor(registry: registry) { profile in creating = false; open(profile) } }
    }
    private func open(_ profile: BrowserProfile) {
        do { try registry.select(profile.id); openWindow(id: "browser", value: BrowserWindowRequest(profileID: profile.id)) }
        catch { self.error = error.localizedDescription }
    }
}

private struct BrowserProfileEditor: View {
    var profile: BrowserProfile?
    var registry: BrowserProfileStore
    var onSave: (BrowserProfile) -> Void
    @State private var name = ""
    @State private var icon = "person.crop.circle"
    @State private var accent: BrowserProfileAccent = .mint
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(profile == nil ? "Add browser profile" : "Edit browser profile").font(.title2.weight(.semibold))
            TextField("Profile name", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Profile name")
            HStack { ForEach(BrowserProfile.allowedIcons, id: \.self) { value in
                Button { icon = value } label: { Image(systemName: value).font(.title2).frame(width: 36, height: 36).background(icon == value ? accent.color.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain).accessibilityLabel(value)
            } }
            HStack { ForEach(BrowserProfileAccent.allCases) { value in
                Button { accent = value } label: { Circle().fill(value.color).frame(width: 25, height: 25).padding(4).overlay { if accent == value { Circle().stroke(value.color, lineWidth: 2) } } }.buttonStyle(.plain).accessibilityLabel(value.rawValue)
            } }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            HStack { Spacer(); Button("Cancel") { dismiss() }; Button(profile == nil ? "Create profile" : "Save") { save() }.keyboardShortcut(.defaultAction) }
        }.padding(28).frame(width: 410)
            .onAppear { if let profile { name = profile.name; icon = profile.icon; accent = profile.accent } }
    }
    private func save() {
        do {
            if let profile { try registry.update(id: profile.id, name: name, icon: icon, accent: accent); onSave(registry.profile(for: profile.id)!) }
            else { onSave(try registry.create(name: name, icon: icon, accent: accent)) }
        } catch { self.error = error.localizedDescription }
    }
}

#endif
