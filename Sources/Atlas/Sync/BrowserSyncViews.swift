import SwiftUI

struct BrowserSyncSettingsSection: View {
    @Bindable var sync: BrowserSyncStore
    var body: some View {
        #if os(macOS)
        SettingsSection("Browsing data") {
            SettingsToggle("Sync automatically", detail: "Share bookmarks, history and open tabs with your other devices. Private windows stay on this Mac.",
                isOn: Binding(get: { sync.enabled }, set: { sync.setEnabled($0) }))
            if sync.profileMismatch {
                SettingsNote(BrowserSyncError.profileMismatch.localizedDescription, icon: "person.crop.circle.badge.exclamationmark")
            }
        }
        #else
        Section {
            Toggle("Sync with your account", isOn: Binding(get: { sync.enabled }, set: { sync.setEnabled($0) }))
            HStack { Text("Last synced"); Spacer(); status }
            if let message = sync.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            Button("Sync now") { Task { await sync.syncNow() } }.disabled(!sync.enabled || sync.isSyncing)
        } header: { Text("Sync") } footer: {
            Text("Bookmarks, recent history and tabs sync between your devices. Private browsing stays on this device.")
        }
        #endif
    }
    #if os(iOS)
    private var status: some View {
        HStack(spacing: 7) {
            if sync.isSyncing { ProgressView().controlSize(.small) }
            if let date = sync.lastSynced { Text(date, style: .relative).foregroundStyle(.secondary) }
            else { Text(sync.isSyncing ? "Syncing…" : "Not yet").foregroundStyle(.secondary) }
        }.font(.caption)
    }
    #endif
}

struct SyncedTabsView: View {
    @Bindable var sync: BrowserSyncStore
    var onOpen: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    private var emptyDescription: String {
        #if os(macOS)
        if !sync.enabled { return "Turn on automatic sync in Settings to see your other tabs." }
        if sync.profileMismatch { return BrowserSyncError.profileMismatch.localizedDescription }
        return "Sign in to the same account on another device to see its open tabs here."
        #else
        return sync.message ?? "Sign in to TACTIX Meridian on another device. Its open tabs will appear here."
        #endif
    }
    var body: some View {
        NavigationStack {
            List {
                if sync.remoteTabs.isEmpty {
                    ContentUnavailableView("Your tabs, everywhere", systemImage: "rectangle.on.rectangle",
                        description: Text(emptyDescription))
                        .listRowSeparator(.hidden)
                }
                ForEach(sync.remoteTabs) { tab in
                    Button { onOpen(tab.url) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(tab.title.isEmpty ? tab.url : tab.title).font(.body).lineLimit(2)
                                Text(tab.deviceName + " · " + (URL(string: tab.url)?.host ?? tab.url))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.navigationTitle("Tabs from other devices")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    #if os(iOS)
                    ToolbarItem(placement: .automatic) { Button { Task { await sync.syncNow() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }.disabled(sync.isSyncing) }
                    #endif
                }
                #if os(macOS)
                .onAppear { sync.scheduleSync() }
                #else
                .task { await sync.syncNow() }
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 530, minHeight: 430)
        #endif
    }
}
