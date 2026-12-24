import SwiftUI
import UniformTypeIdentifiers

struct PhoneImportPage: View {
    var browser: PhoneBrowserStore
    @State private var selecting = false
    @State private var reading = false
    @State private var preview: BrowserImportPreview?
    @State private var kinds: Set<BrowserImportKind> = [.bookmarks, .history]
    @State private var message: String?
    @State private var receipt: BrowserImportReceipt?
    @State private var showFileImport = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Phase: Hashable { case idle, reading, preview, complete, failed }
    private var phase: Phase {
        if reading { return .reading }
        if message != nil { return .failed }
        if receipt != nil { return .complete }
        return preview == nil ? .idle : .preview
    }
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "macbook.and.iphone").font(.system(size: 30, weight: .light))
                            .foregroundStyle(.blue).frame(width: 56, height: 56)
                            .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Bring your browser with you").font(.headline)
                            Text("Import on Mac. Enjoy it on iPhone.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Text("Meridian on your Mac detects your browsers and imports bookmarks and history automatically. Sign in to the same Meridian account and enable sync on both devices to see them here.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 8)
            } footer: {
                Text("iOS keeps other browsers’ data private, so Meridian cannot read their storage directly on iPhone.")
            }
            Section {
                DisclosureGroup("Import an export file", isExpanded: $showFileImport) {
                phaseSummary
                Text("Export bookmarks or history from your previous browser, save the files in Files, then choose them here.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Choose export files…") { selecting = true }.disabled(reading)
                if reading { Text("Reading export…").font(.subheadline).foregroundStyle(.secondary) }
                }
            } footer: { Text("Bookmarks HTML works with Safari, Chrome, Edge, Brave and Firefox. History supports Safari JSON, Chrome Takeout JSON and supported CSV exports. Expand ZIP archives in Files first.") }
            if let preview {
                Section("Preview") {
                    ForEach(BrowserImportKind.allCases) { kind in
                        Toggle(isOn: Binding(
                            get: { kinds.contains(kind) },
                            set: { if $0 { kinds.insert(kind) } else { kinds.remove(kind) } })) {
                                Text("\(kind.title) (\(preview.count(kind)))")
                                    .contentTransition(reduceMotion ? .opacity : .numericText())
                                    .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: preview.count(kind))
                            }
                            .disabled(preview.count(kind) == 0)
                    }
                    if preview.skippedCount + preview.duplicateCount > 0 {
                        Text("\(preview.skippedCount) unsupported entries and \(preview.duplicateCount) duplicates skipped.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(preview.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    Button("Import selected data") {
                        do { receipt = try browser.library.applyBrowserImport(preview, kinds: kinds); self.preview = nil; message = nil }
                        catch { message = error.localizedDescription }
                    }.disabled(kinds.isEmpty || !browser.library.storageAvailable)
                }
            }
            if let receipt {
                Section { Label("Imported \(receipt.bookmarksAdded) bookmarks and \(receipt.historyAdded) history entries.", systemImage: "checkmark.circle")
                    if receipt.duplicatesSkipped > 0 { Text("\(receipt.duplicatesSkipped) existing entries kept.").font(.caption).foregroundStyle(.secondary) }
                    if receipt.historyCapacitySkipped > 0 { Text("Some older imported history didn't fit the 3,000-entry history limit.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if let message { Section { Label(message, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary) } }
            Section { Text("Import adds to your saved library. Existing bookmarks and history are preserved. Imported data joins account sync when it is enabled.").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("Import browser data").navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $selecting, allowedContentTypes: [.html, .json, .commaSeparatedText, .plainText], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): read(urls)
                case .failure(let error): message = error.localizedDescription
                }
            }
    }
    private var phaseSummary: some View {
        HStack(spacing: 9) {
            ZStack {
                if reading {
                    ProgressView().controlSize(.small).transition(.opacity)
                } else {
                    Image(systemName: phaseSymbol).id(phase).transition(.opacity)
                }
            }.frame(width: 24, height: 24).accessibilityHidden(true)
                .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: phase)
            Text("Bring your browser with you")
        }.font(.headline).padding(.vertical, 4)
    }
    private var phaseSymbol: String {
        switch phase {
        case .idle: "square.and.arrow.down"
        case .reading: "arrow.down"
        case .preview: "doc.text.magnifyingglass"
        case .complete: "checkmark.circle"
        case .failed: "info.circle"
        }
    }
    private func read(_ urls: [URL]) {
        reading = true; receipt = nil; message = nil
        Task {
            do {
                guard !urls.isEmpty, urls.count <= 20 else { throw BrowserImportError.tooManyEntries }
                let combined = try await Task.detached(priority: .userInitiated) {
                    let loaded = try urls.map { url -> BrowserImportPreview in
                        let scope = url.startAccessingSecurityScopedResource()
                        defer { if scope { url.stopAccessingSecurityScopedResource() } }
                        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard info.isRegularFile == true, let size = info.fileSize, size <= 33_554_432 else { throw BrowserImportError.fileTooLarge }
                        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                        let data = try file.read(upToCount: 33_554_433) ?? Data()
                        return try BrowserImportParser.parse(data, filename: url.lastPathComponent)
                    }
                    return BrowserImportPreview.combining(loaded)
                }.value
                preview = combined; kinds = combined.kinds
            } catch { message = error.localizedDescription }
            reading = false
        }
    }
}
