import SwiftUI
#if os(macOS)
typealias DecorationAvatarStore = ProfileAvatarStore
#else
typealias DecorationAvatarStore = PhoneAvatarStore
#endif

@MainActor struct AvatarDecorationPicker: View {
    let userID: String?
    let displayName: String
    var avatars: DecorationAvatarStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var draftID: String?
    @State private var initialID: String?
    @State private var editingLease: UUID?
    @State private var editingOwner: String?
    @State private var leaseStore: AvatarDecorationStore?
    @State private var ready = false
    @State private var message: String?
    private var decorations: AvatarDecorationStore { avatars.decorations }
    private var entries: [AvatarDecorationEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return decorations.catalog.entries }
        return decorations.catalog.entries.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }
    private var selectedName: String { guard ready else { return "Loading your decoration…" }; return draftID.flatMap { decorations.catalog.entry(for: $0)?.title } ?? (draftID == nil ? "None" : "Current decoration") }

    var body: some View {
        #if os(macOS)
        contents.frame(minWidth: 600, idealWidth: 680, minHeight: 560, idealHeight: 680)
        #else
        NavigationStack { contents.navigationTitle("Avatar decorations").navigationBarTitleDisplayMode(.inline) }
        #endif
    }
    private var contents: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HStack { Text("Avatar decorations").font(.title2.weight(.semibold)); Spacer() }.padding(22)
            #endif
            HStack(spacing: 24) {
                livePreview.frame(width: 110, height: 110)
                VStack(alignment: .leading, spacing: 7) {
                    Text(displayName).font(.headline)
                    Text(selectedName).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Your picture stays unchanged. Only the decoration is saved.").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 26).padding(.vertical, 14)
            Divider()
            TextField("Search decorations", text: $search).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search decorations").padding(.horizontal, 20).padding(.vertical, 12)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 145), spacing: 12)], spacing: 12) {
                    cell(nil)
                    ForEach(entries) { cell($0) }
                }.padding(20)
                if entries.isEmpty && !search.isEmpty {
                    ContentUnavailableView.search(text: search).padding(.vertical, 24)
                } else if decorations.catalog.entries.isEmpty {
                    Text("The decoration collection is unavailable. Your current choice has been kept.")
                        .font(.callout).foregroundStyle(.secondary).padding(24)
                }
            }
            Divider()
            VStack(spacing: 10) {
                if let error = message ?? decorations.errorMessage { Text(error).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    Text("\(decorations.catalog.entries.count) decorations").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!ready || !decorations.storageAvailable || draftID == initialID)
                }
            }.padding(18)
        }
        .task(id: userID) {
            await avatars.load(for: userID)
            guard !Task.isCancelled else { return }
            editingOwner = userID; leaseStore = decorations
            editingLease = decorations.beginEditing(for: userID)
            draftID = decorations.selectedID(for: userID); initialID = draftID; ready = true
        }
        .onChange(of: userID) { _, _ in ready = false; endLease(); dismiss() }
        .onChange(of: ObjectIdentifier(avatars)) { _, _ in ready = false; endLease(); dismiss() }
        .onDisappear { endLease() }
    }
    @ViewBuilder private var livePreview: some View {
        #if os(macOS)
        ProfileAvatar(userID: userID, size: 88, displayName: displayName, store: avatars, decorationPreview: ready ? .selection(draftID) : .stored)
        #else
        PhoneProfileAvatar(userID: userID, displayName: displayName, size: 88, store: avatars, decorationPreview: ready ? .selection(draftID) : .stored)
        #endif
    }
    private func cell(_ entry: AvatarDecorationEntry?) -> some View {
        Button { guard ready else { return }; draftID = entry?.id; message = nil } label: {
            AvatarDecorationCell(entry: entry, assets: decorations.assets, baseImage: avatars.image(for: userID)?.frames.first,
                                 selected: draftID == entry?.id)
        }.buttonStyle(.plain).disabled(!ready)
            .accessibilityLabel(entry?.title ?? "None")
            .accessibilityHint(entry?.animated == true ? "Animated decoration. Select to preview." : "Select to preview.")
            .accessibilityAddTraits(draftID == entry?.id ? .isSelected : [])
    }
    private func save() {
        guard ready, editingOwner == userID, leaseStore === decorations, editingLease != nil else {
            message = "Your profile changed. Reopen decorations to edit this profile."; return
        }
        do {
            try decorations.setSelection(draftID, for: userID)
            endLease()
            dismiss()
        } catch { message = error.localizedDescription }
    }
    private func endLease() {
        if let editingLease { leaseStore?.endEditing(editingLease) }
        editingLease = nil; leaseStore = nil
    }
}

@MainActor private struct AvatarDecorationCell: View {
    let entry: AvatarDecorationEntry?
    let assets: AvatarDecorationAssets
    let baseImage: CGImage?
    let selected: Bool
    @State private var still: CGImage?
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.07)).frame(width: 49, height: 49)
                if let baseImage {
                    Image(decorative: baseImage, scale: 1).resizable().scaledToFill().frame(width: 49, height: 49).clipShape(Circle())
                } else { Image(systemName: "person.fill").foregroundStyle(.secondary).font(.system(size: 24)) }
                if let still { Image(decorative: still, scale: 1).resizable().scaledToFit().frame(width: 66, height: 66) }
            }.frame(height: 76).frame(maxWidth: .infinity)
            Text(entry?.title ?? "None").font(.caption).foregroundStyle(.primary).lineLimit(2).frame(height: 30, alignment: .top)
        }
        .padding(8).frame(maxWidth: .infinity)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).stroke(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1) }
        .contentShape(RoundedRectangle(cornerRadius: 13))
        .task(id: entry?.id) { if let entry { still = await assets.preview(for: entry) } else { still = nil } }
        .accessibilityElement(children: .ignore)
    }
}
