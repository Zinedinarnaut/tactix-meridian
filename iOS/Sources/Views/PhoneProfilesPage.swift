import SwiftUI

struct PhoneProfilesPage: View {
    var profiles: BrowserProfileStore
    var onSelectProfile: (BrowserProfile) -> Void
    @State private var editing: EditorRoute?
    private struct EditorRoute: Identifiable { let id = UUID(); var profile: BrowserProfile? }
    var body: some View {
        List {
            Section {
                ForEach(profiles.profiles) { profile in
                    HStack(spacing: 12) {
                        Button {
                            onSelectProfile(profile)
                        } label: {
                            HStack(spacing: 13) {
                                PhoneBrowserProfileMark(profile: profile, size: 38)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(profile.name).font(.headline).foregroundStyle(.primary)
                                    if profile.isLegacyDefault { Text("Original browsing data").font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer(minLength: 4)
                                if profile.id == profiles.selectedProfileID { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("\(profile.name)\(profile.id == profiles.selectedProfileID ? ", current profile" : "")")
                        Button { editing = EditorRoute(profile: profile) } label: {
                            Image(systemName: "pencil").frame(width: 40, height: 40)
                        }.buttonStyle(.borderless).accessibilityLabel("Edit \(profile.name)")
                    }.padding(.vertical, 5)
                }
                Button("New browser profile", systemImage: "plus") { editing = EditorRoute(profile: nil) }
                    .disabled(!profiles.isLoaded)
            } footer: {
                Text("Profiles keep website sign-ins, tabs, history and bookmarks separate. Switching keeps your open pages and edits in their profile.")
            }
            if let error = profiles.errorMessage {
                Section { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
        }.navigationTitle("Browser profiles").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { route in
                PhoneBrowserProfileEditor(profiles: profiles, profile: route.profile) { profile, created in
                    editing = nil
                    if created { onSelectProfile(profile) }
                }
            }
    }
}

struct PhoneBrowserProfileMark: View {
    var profile: BrowserProfile
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: profile.icon).font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(profile.accent.color)
            .frame(width: size, height: size)
            .background(profile.accent.color.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

private struct PhoneBrowserProfileEditor: View {
    var profiles: BrowserProfileStore
    var profile: BrowserProfile?
    var saved: (BrowserProfile, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var name: String
    @State private var icon: String
    @State private var accent: BrowserProfileAccent
    @State private var error: String?
    @FocusState private var nameFocused: Bool
    private let icons = BrowserProfile.allowedIcons
    init(profiles: BrowserProfileStore, profile: BrowserProfile?, saved: @escaping (BrowserProfile, Bool) -> Void) {
        self.profiles = profiles; self.profile = profile; self.saved = saved
        _name = State(initialValue: profile?.name ?? "")
        _icon = State(initialValue: profile?.icon ?? "person.crop.circle")
        _accent = State(initialValue: profile?.accent ?? .mint)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Profile name", text: $name).textInputAutocapitalization(.words).autocorrectionDisabled()
                        .focused($nameFocused).submitLabel(.done).onSubmit(save)
                }
                Section("Appearance") {
                    Picker("Color", selection: $accent) {
                        ForEach(BrowserProfileAccent.allCases, id: \.self) { value in
                            Label(value.rawValue.capitalized, systemImage: "circle.fill").foregroundStyle(value.color).tag(value)
                        }
                    }.pickerStyle(.menu)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(icons, id: \.self) { value in
                            Button { icon = value } label: {
                                Image(systemName: value).font(.title3).foregroundStyle(icon == value ? accent.color : .secondary)
                                    .scaleEffect(!reduceMotion && icon == value ? 1.08 : 1)
                                    .frame(maxWidth: .infinity).frame(height: 50)
                                    .background(icon == value ? accent.color.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                                    .animation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion), value: icon)
                                    .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: accent)
                            }.buttonStyle(PhonePressButtonStyle()).accessibilityLabel(value.replacingOccurrences(of: ".", with: " "))
                                .accessibilityAddTraits(icon == value ? .isSelected : [])
                        }
                    }.padding(.vertical, 7)
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) } }
            }.navigationTitle(profile == nil ? "New profile" : "Edit profile").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
    private func save() {
        do {
            if let profile {
                try profiles.update(id: profile.id, name: name, icon: icon, accent: accent)
                if let updated = profiles.profiles.first(where: { $0.id == profile.id }) { saved(updated, false) }
            } else { saved(try profiles.create(name: name, icon: icon, accent: accent), true) }
        } catch { self.error = error.localizedDescription }
    }
}
