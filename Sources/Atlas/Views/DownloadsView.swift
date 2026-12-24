import ChromiumBridge
import AppKit
import SwiftUI

struct DownloadsButton: View {
    @Bindable var store: BrowserStore
    var body: some View {
        let count = store.transferQueue.activeCount
        ChromeButton(icon: "arrow.down.circle", label: "Downloads (⇧⌘J)", active: store.showDownloads || count > 0) {
            store.showDownloads.toggle()
        }
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                    .padding(3).allowsHitTesting(false)
            }
        }
        .accessibilityValue(count == 0 ? "" : "\(count) in progress")
        .popover(isPresented: $store.showDownloads, arrowEdge: .bottom) {
            DownloadsView(store: store)
        }
    }
}

struct DownloadsView: View {
    let store: BrowserStore
    var body: some View {
        let active = store.transferQueue.activeItems
        let recent = store.downloads.filter { !$0.active }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Downloads").font(.system(size: 15, weight: .semibold))
                Spacer()
                if !recent.isEmpty {
                    Button("Clear list") { store.downloads.removeAll { !$0.active } }
                        .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 11.5))
                        .help("Remove finished entries from this list. Files stay on your Mac.")
                }
                ChromeButton(icon: "folder", label: "Open Downloads folder") {
                    if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        NSWorkspace.shared.open(folder)
                    }
                }
            }.padding(.leading, 16).padding(.trailing, 9).padding(.vertical, 9)
            Divider()
            if store.downloads.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.to.line.compact")
                        .font(.system(size: 22, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 46, height: 46).background(Color.primary.opacity(0.05), in: Circle())
                    Text("No downloads yet").font(.system(size: 13, weight: .semibold))
                    Text("Files you download in this window will appear here.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 30)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        rows("In progress", items: active)
                        rows("Recent", items: recent)
                    }.padding(.horizontal, 7).padding(.bottom, 7)
                }
                .frame(height: min(400, CGFloat(store.downloads.count * 65 + (active.isEmpty || recent.isEmpty ? 34 : 61))))
            }
        }.frame(width: 370).background(AtlasTheme.canvas)
    }

    @ViewBuilder private func rows(_ title: String, items: [DownloadItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 27)
            ForEach(items) { item in
                DownloadRow(item: item, store: store)
            }
        }
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    let store: BrowserStore
    @State private var hovered = false
    private var source: NCChromiumView? {
        store.tabs.first { $0.id == item.sourceTabID }?.webView
    }

    var body: some View {
        HStack(spacing: 11) {
            if let file = item.fileURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                    .resizable().scaledToFit().frame(width: 34, height: 34)
            } else {
                Image(systemName: item.interrupted ? "exclamationmark.triangle" : item.canceled ? "xmark" : item.paused ? "pause.fill" : "arrow.down")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(item.active ? Color.accentColor : .secondary)
                    .frame(width: 34, height: 34).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    .truncationMode(.middle).help(item.name)
                if item.active {
                    if let fraction = item.progress {
                        ProgressView(value: fraction).progressViewStyle(.linear).controlSize(.small)
                            .tint(item.paused ? Color.secondary : Color.accentColor)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                Text(item.detail).font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.88)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 1) {
                if item.active {
                    ChromeButton(icon: item.paused ? "play.fill" : "pause", label: item.paused ? "Resume download" : "Pause download") {
                        perform { item.paused ? $0.resumeDownload(item.id) : $0.pauseDownload(item.id) }
                    }
                    ChromeButton(icon: "xmark", label: "Cancel download") { perform { $0.cancelDownload(item.id) } }
                } else if let file = item.fileURL {
                    ChromeButton(icon: "magnifyingglass", label: "Show in Finder") {
                        guard FileManager.default.fileExists(atPath: file.path) else {
                            store.transientError = "This file has been moved or removed."
                            return
                        }
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }
                }
            }.fixedSize()
        }.padding(.horizontal, 10).frame(height: 65)
            .background(Color.primary.opacity(hovered ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 9))
            .onHover { hovered = $0 }
            .contextMenu {
                if !item.active {
                    Button("Remove from list") { store.downloads.removeAll { $0.id == item.id && !$0.active } }
                }
            }
    }

    private func perform(_ action: (NCChromiumView) -> Bool) {
        guard store.transferQueue.activeItems.contains(where: {
            $0.id == item.id && $0.sourceTabID == item.sourceTabID && $0.paused == item.paused
        }), let source, action(source) else {
            store.transientError = "TACTIX Meridian can’t control this download anymore. Check your Downloads folder."
            return
        }
    }
}

extension DownloadItem {
    var detail: String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file) }
        if canceled { return "Canceled" }
        if interrupted { return "Interrupted" }
        if complete { return receivedBytes > 0 ? "Complete · " + size(receivedBytes) : "Complete" }
        let amount = totalBytes > 0 ? size(receivedBytes) + " of " + size(totalBytes) : size(receivedBytes)
        if paused { return "Paused · " + amount }
        if bytesPerSecond > 0 { return amount + " · " + size(bytesPerSecond) + "/s" }
        if receivedBytes == 0 && totalBytes <= 0 { return "Starting…" }
        return amount
    }
}
