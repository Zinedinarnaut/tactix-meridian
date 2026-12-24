import SwiftUI

@MainActor struct AtlasClipboardView: View {
    let clipboard: AtlasClipboardStore
    @State private var query = ""
    @State private var confirming = false
    @State private var copied: UUID?
    @State private var hovered: UUID?
    @State private var copyError = false

    private var items: [AtlasClipboardEntry] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return clipboard.entries.filter {
            search.isEmpty || ($0.image != nil ? "Image" : $0.text).localizedStandardContains(search)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack(spacing: 12) {
                    Image(systemName: "list.clipboard").font(.system(size: 20, weight: .medium))
                        .frame(width: 43, height: 43).foregroundStyle(.teal)
                        .background(Color.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    Text("Clipboard History").font(.system(size: 23, weight: .semibold))
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Circle().fill(clipboard.enabled ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                        Text(clipboard.enabled ? "Saving new copies" : "Capture is off").font(.headline)
                        Spacer()
                        Toggle("Save clipboard history", isOn: Binding(get: { clipboard.enabled }, set: { clipboard.setEnabled($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(!clipboard.ready)
                    }
                    Text("When on, TACTIX Meridian saves up to 40 recent text and image copies while this profile is active. They stay encrypted on this Mac. Private windows are excluded.")
                    Text("Sensitive items can slip through. Pause before copying passwords or other secrets.")
                        .fontWeight(.medium)
                }.font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
                    .padding(17).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
                if let error = clipboard.error { Text(error).foregroundStyle(.red) }
                if copyError { Text("Couldn’t copy this item. Try again.").foregroundStyle(.red) }
                if !clipboard.entries.isEmpty {
                    HStack(spacing: 15) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Search copies", text: $query).textFieldStyle(.plain)
                        }.padding(10).background(AtlasTheme.chrome, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(AtlasTheme.line))
                        Button("Clear all") { confirming = true }.buttonStyle(SettingsActionButtonStyle())
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView(clipboard.entries.isEmpty ? "No copies saved" : "No matches",
                        systemImage: "doc.on.clipboard", description: Text(clipboard.entries.isEmpty
                            ? (clipboard.enabled ? "Copy some text or a picture in TACTIX Meridian to see it here." : "Turn on capture to start saving new copies.")
                            : "Try another search.")).padding(.vertical, 42)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in row(item) }
                    }
                }
            }.padding(25).frame(maxWidth: 790).frame(maxWidth: .infinity)
        }.background(AtlasTheme.canvas)
            .confirmationDialog("Clear all saved copies for this profile?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Clear all", role: .destructive) { clipboard.clear(); query = "" }
            } message: { Text("The current system clipboard will stay as it is.") }
            .task(id: copied) {
                guard copied != nil else { return }
                do { try await Task.sleep(for: .seconds(1.5)); copied = nil } catch {}
            }
    }

    private func row(_ item: AtlasClipboardEntry) -> some View {
        HStack(spacing: 10) {
            Button {
                copyError = !clipboard.copy(item)
                copied = copyError ? nil : item.id
            } label: {
                HStack(spacing: 13) {
                    if let bytes = item.image, let image = NSImage(data: bytes) {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 78, height: 61)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: "text.alignleft").foregroundStyle(.secondary).frame(width: 27)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.image != nil ? "Image" : item.text).lineLimit(3).multilineTextAlignment(.leading)
                        Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 1)
                    Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied == item.id ? Color.green : .secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Copy again")
            Button { clipboard.remove(item.id) } label: {
                Image(systemName: "trash").foregroundStyle(.secondary).frame(width: 26, height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Remove from history").accessibilityLabel("Remove from history")
        }.padding(12).background(Color.primary.opacity(hovered == item.id ? 0.06 : 0.023), in: RoundedRectangle(cornerRadius: 11))
            .onHover { over in hovered = over ? item.id : nil }
    }
}
