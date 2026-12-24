#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BrowserImportPanel: View {
    var library: LibraryStore
    @State private var showingFileImport = false
    init(library: LibraryStore? = nil) { self.library = library ?? .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            BrowserAutomaticImportPanel(library: library).id(ObjectIdentifier(library))
            DisclosureGroup("Import from an export file", isExpanded: $showingFileImport) {
                BrowserExportImportPanel(library: library).padding(.top, 16)
            }.font(.system(size: 12.5)).tint(.primary)
        }
    }
}

/// File exports remain a secondary route for data from another computer.
@MainActor
private struct BrowserExportImportPanel: View {
    @Bindable var library: LibraryStore
    @State private var source: BrowserExportSource = .safari
    @State private var preview: BrowserImportPreview?
    @State private var kinds: Set<BrowserImportKind> = Set(BrowserImportKind.allCases)
    @State private var filenames: [String] = []
    @State private var isReading = false
    @State private var isApplying = false
    @State private var status = ""
    @State private var error: String?
    @State private var receipt: BrowserImportReceipt?
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var isVisible = true

    init(library: LibraryStore? = nil) { self.library = library ?? .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection("Import from another browser", subtitle: "Add bookmarks and history from the export files you choose.") {
                SettingsRow("Browser") {
                    SettingsChoicePicker(title: "Browser", selection: $source,
                        choices: BrowserExportSource.allCases.map { SettingsChoice($0.rawValue, value: $0) })
                }
                Divider().padding(.horizontal, 14)
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 8) {
                        Image(systemName: "safari").foregroundStyle(.secondary)
                        Text(source.rawValue).font(.system(size: 12, weight: .medium))
                        if source.installedApplication != nil { Text("Installed").font(.system(size: 10.5)).foregroundStyle(.secondary) }
                        Spacer()
                        Link("Export instructions", destination: source.helpURL).font(.system(size: 11.5))
                    }
                    Text(source.instructions).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(preview == nil ? "Choose export files…" : "Choose different files…") { chooseFiles() }
                            .buttonStyle(SettingsActionButtonStyle(prominent: preview == nil)).disabled(isReading || isApplying)
                        if isReading { ProgressView().controlSize(.small); Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                    }
                }.padding(14)
            }
            if let preview { previewContent(preview) }
            if let receipt {
                SettingsSection("Import complete") {
                    SettingsNote("Added \(receipt.bookmarksAdded) saved \(receipt.bookmarksAdded == 1 ? "site" : "sites") and \(receipt.historyAdded) history entries.", icon: "checkmark.circle")
                    if receipt.duplicatesSkipped > 0 || receipt.invalidSkipped > 0 || receipt.historyCapacitySkipped > 0 {
                        SettingsNote("Skipped \(receipt.duplicatesSkipped) duplicates, \(receipt.invalidSkipped) unsupported entries and \(receipt.historyCapacitySkipped) entries beyond the history limit.")
                    }
                }
            }
            if let error { Label(error, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            SettingsNote("Only the files you choose are read. Passwords, cookies and payment information are not imported. Your source files stay unchanged.", icon: "hand.raised")
                .padding(.horizontal, -14)
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; generation = UUID(); operation?.cancel(); isReading = false }
    }
    private func previewContent(_ preview: BrowserImportPreview) -> some View {
        let plan = mergePlan(preview)
        return SettingsSection("Review import", subtitle: preview.sourceDescription) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(filenames.enumerated()), id: \.offset) { _, name in Label(name, systemImage: "doc").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 22) {
                    ForEach(BrowserImportKind.allCases) { kind in
                        Toggle(isOn: Binding(get: { kinds.contains(kind) }, set: { enabled in if enabled { kinds.insert(kind) } else { kinds.remove(kind) } })) {
                            Text("\(kind.title) · \(preview.count(kind))").font(.system(size: 12))
                        }.toggleStyle(.checkbox).disabled(preview.count(kind) == 0 || isApplying)
                    }
                }
                Divider()
                ForEach(Array(preview.entries.filter { kinds.contains($0.kind) }.prefix(4))) { entry in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: entry.kind == .bookmarks ? "bookmark" : "clock").foregroundStyle(.secondary).frame(width: 14)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.system(size: 12)).lineLimit(1)
                            Text(entry.url).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.accessibilityElement(children: .combine)
                }
                if preview.entries.isEmpty { Text("No supported bookmarks or history entries were found.").font(.system(size: 12)).foregroundStyle(.secondary) }
                Text("Ready to add \(plan.receipt.bookmarksAdded) saved \(plan.receipt.bookmarksAdded == 1 ? "site" : "sites") and \(plan.receipt.historyAdded) history entries. \(plan.receipt.duplicatesSkipped) duplicates will be skipped.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if plan.receipt.invalidSkipped > 0 { Text("\(plan.receipt.invalidSkipped) entries with unsupported URLs or dates were skipped.").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                if plan.receipt.historyCapacitySkipped > 0 {
                    Text("Your existing history stays intact. \(plan.receipt.historyCapacitySkipped) imported entries will be skipped to keep the 3,000-entry limit.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                ForEach(preview.warnings, id: \.self) { Text($0).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                if !library.storageAvailable { Text(library.storageError ?? "Unlock encrypted storage before importing.").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                HStack {
                    Text("Existing saved sites are kept.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Import \(plan.receipt.totalAdded) \(plan.receipt.totalAdded == 1 ? "item" : "items")") { apply(preview) }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(isReading || isApplying || !library.storageAvailable || plan.receipt.totalAdded == 0)
                }.padding(.top, 2)
            }.padding(14)
        }
    }
    private func mergePlan(_ preview: BrowserImportPreview) -> BrowserImportPlan {
        BrowserImportMerge.plan(preview, kinds: kinds,
            existingBookmarks: library.bookmarks.map { BrowserImportEntry(id: $0.id, kind: .bookmarks, url: $0.url, title: $0.title, date: $0.date) },
            existingHistory: library.history.map { BrowserImportEntry(id: $0.id, kind: .history, url: $0.url, title: $0.title, date: $0.date) })
    }
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "Choose browser export files"; panel.prompt = "Preview import"
        panel.message = "Bookmarks HTML, Safari or Chrome history JSON, or history CSV. Expand ZIP archives in Finder first."
        panel.allowedContentTypes = [.html, .json, .commaSeparatedText, .plainText]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.begin { response in if response == .OK && isVisible { read(panel.urls) } }
    }
    private func read(_ urls: [URL]) {
        guard !urls.isEmpty, urls.count <= 20 else { error = "Choose up to 20 export files at once."; return }
        operation?.cancel()
        let token = UUID(); generation = token
        receipt = nil; error = nil; isReading = true; status = "Reading export files…"
        operation = Task {
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    var parts: [BrowserImportPreview] = []
                    var totalBytes = 0, totalEntries = 0
                    for (index, url) in urls.enumerated() {
                        try Task.checkCancellation()
                        Task { @MainActor in if generation == token && isReading { status = "Reading \(index + 1) of \(urls.count)…" } }
                        let data = try BrowserImportFileReader.read(url)
                        totalBytes += data.count
                        guard totalBytes <= 64 * 1_024 * 1_024 else { throw BrowserImportError.fileTooLarge }
                        let part = try BrowserImportParser.parse(data, filename: url.lastPathComponent)
                        totalEntries += part.entries.count
                        guard totalEntries <= 100_000 else { throw BrowserImportError.tooManyEntries }
                        parts.append(part)
                    }
                    let combined = BrowserImportPreview.combining(parts)
                    guard combined.entries.count <= 100_000 else { throw BrowserImportError.tooManyEntries }
                    return combined
                }
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard generation == token, !Task.isCancelled else { return }
                preview = result; filenames = urls.map(\.lastPathComponent); kinds = result.kinds
                isReading = false
            } catch is CancellationError { if generation == token { isReading = false } }
            catch { if generation == token { isReading = false; self.error = error.localizedDescription } }
        }
    }
    private func apply(_ preview: BrowserImportPreview) {
        guard library.storageAvailable, !isApplying else { return }
        isApplying = true; error = nil
        defer { isApplying = false }
        do { receipt = try library.applyBrowserImport(preview, kinds: kinds); self.preview = nil; filenames = [] }
        catch { self.error = "Import could not finish. You can safely retry; duplicate entries are skipped. " + error.localizedDescription }
    }
}
#endif
