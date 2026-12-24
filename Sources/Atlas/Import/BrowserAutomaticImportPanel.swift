#if os(macOS)
import AppKit
import SwiftUI

@MainActor
struct BrowserAutomaticImportPanel: View {
    let library: LibraryStore
    @State private var sources: [InstalledBrowserImportSource] = []
    @State private var applicationIcons: [URL: NSImage] = [:]
    @State private var selectedID: String?
    @State private var kinds: Set<BrowserImportKind> = [.bookmarks, .history]
    @State private var discovering = true
    @State private var importing = false
    @State private var warnings: [String] = []
    @State private var error: String?
    @State private var receipt: BrowserImportReceipt?
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var selected: InstalledBrowserImportSource? { sources.first { $0.id == selectedID } }
    private var browserChoices: [InstalledBrowserImportSource] {
        var names = Set<String>()
        return sources.filter { names.insert($0.browserName).inserted }
    }
    private var selectedProfiles: [InstalledBrowserImportSource] { sources.filter { $0.browserName == selected?.browserName } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            selectionPanel
            VStack(alignment: .leading, spacing: 16) {
                Text("Import data from another browser")
                    .font(.system(size: 24, weight: .semibold)).tracking(-0.6)
                Text("Choose a browser and profile to import bookmarks and history into TACTIX Meridian.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                if selectedProfiles.count > 1 {
                    HStack {
                        Text("Browser profile").font(.system(size: 12.5))
                        Spacer()
                        SettingsChoicePicker(title: "Browser profile", selection: Binding(get: { selectedID ?? "" }, set: { id in
                            selectedID = id; receipt = nil; error = nil; warnings = []
                        }), choices: selectedProfiles.map { SettingsChoice(profileLabel($0), value: $0.id) })
                    }.disabled(importing)
                }
                HStack(spacing: 22) {
                    ForEach(BrowserImportKind.allCases) { kind in
                        Toggle(kind.title, isOn: Binding(get: { kinds.contains(kind) }, set: { enabled in
                            if enabled { kinds.insert(kind) } else { kinds.remove(kind) }
                        })).toggleStyle(.checkbox)
                            .disabled(importing || selected?.availableKinds.contains(kind) != true)
                    }
                }.font(.system(size: 12.5)).padding(.vertical, 3)
                if let receipt {
                    Label("Imported \(receipt.bookmarksAdded) bookmarks and \(receipt.historyAdded) history entries.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.green)
                    if receipt.duplicatesSkipped > 0 {
                        Text("\(receipt.duplicatesSkipped) existing items were kept without duplicates.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    if receipt.invalidSkipped > 0 || receipt.historyCapacitySkipped > 0 {
                        Text("Skipped \(receipt.invalidSkipped) unsupported entries and \(receipt.historyCapacitySkipped) older entries beyond the 3,000-entry history limit.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                if let error { Label(error, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                ForEach(warnings, id: \.self) { Text($0).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Scan again", systemImage: "arrow.clockwise") { scan() }
                        .buttonStyle(SettingsActionButtonStyle()).disabled(discovering || importing)
                    Spacer(minLength: 12)
                    if importing { ProgressView().controlSize(.small); Text("Importing…").font(.system(size: 12)).foregroundStyle(.secondary) }
                    Button { startImport() } label: {
                        Text(receipt == nil ? "Start import" : "Import again")
                            .font(.system(size: 13, weight: .semibold)).frame(minWidth: 142).padding(.vertical, 12)
                            .foregroundStyle(AtlasTheme.canvas)
                            .background(Color.primary, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                        .disabled(discovering || importing || selected == nil || !library.storageAvailable || effectiveKinds.isEmpty)
                        .opacity(discovering || importing || selected == nil || !library.storageAvailable || effectiveKinds.isEmpty ? 0.4 : 1)
                }.padding(.top, 4)
                Text("Your other browser stays unchanged. Passwords and website sign-ins stay with that browser. Imported items sync to your iPhone when account sync is enabled.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                if !library.storageAvailable { Text(library.storageError ?? "Unlock encrypted storage to import.").font(.system(size: 12)).foregroundStyle(.secondary) }
            }.padding(26).frame(maxWidth: .infinity, alignment: .leading).background(AtlasTheme.canvas)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) }
        .task { scan() }
        .onDisappear { generation = UUID(); operation?.cancel(); importing = false; discovering = false }
    }

    private var effectiveKinds: Set<BrowserImportKind> { kinds.intersection(selected?.availableKinds ?? []) }
    private var selectionPanel: some View {
        VStack(spacing: 0) {
            if discovering {
                HStack(spacing: 12) { ProgressView().controlSize(.small); Text("Finding your browsers…").font(.system(size: 13)) }
                    .frame(maxWidth: .infinity).frame(height: 144)
            } else if sources.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "safari").font(.system(size: 28, weight: .light))
                    Text("No browser data found").font(.system(size: 14, weight: .medium))
                    Text("Open your previous browser once, then scan again.").font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).frame(height: 160)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(browserChoices) { source in
                            browserRow(source)
                            if source.id != browserChoices.last?.id { Divider().padding(.leading, 64).padding(.trailing, 16) }
                        }
                    }.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                        .overlay { RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
                }.scrollIndicators(.visible).frame(height: min(CGFloat(browserChoices.count) * 73, 260))
            }
        }.padding(28).frame(maxWidth: .infinity)
            .background {
                LinearGradient(colors: [Color.blue.opacity(0.23), Color.blue.opacity(0.40)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(alignment: .topLeading) { Circle().fill(.white.opacity(0.25)).frame(width: 230, height: 230).blur(radius: 50).offset(x: -40, y: -100) }
            }
    }

    private func browserRow(_ source: InstalledBrowserImportSource) -> some View {
        Button {
            selectedID = source.id; receipt = nil; error = nil; warnings = []
        } label: {
            HStack(spacing: 14) {
                browserIcon(source).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import from \(source.browserName)").font(.system(size: 14, weight: .medium))
                    Text(profileSummary(source)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                Image(systemName: selected?.browserName == source.browserName ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .light))
                    .foregroundStyle(selected?.browserName == source.browserName ? Color.primary : Color.secondary.opacity(0.4))
                    .contentTransition(.symbolEffect(.replace))
            }.padding(.horizontal, 18).frame(height: 72).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(importing)
            .accessibilityLabel("Import from \(source.browserName), \(profileSummary(source))")
            .accessibilityAddTraits(selected?.browserName == source.browserName ? .isSelected : [])
            .animation(reduceMotion ? nil : AtlasMotion.quick, value: selectedID)
    }
    @ViewBuilder private func browserIcon(_ source: InstalledBrowserImportSource) -> some View {
        if let application = source.applicationURL {
            Image(nsImage: applicationIcons[application] ?? NSImage()).resizable().renderingMode(.original).interpolation(.high).scaledToFit()
        } else {
            Image(systemName: source.engine == .safari ? "safari" : "globe").font(.system(size: 27)).foregroundStyle(.blue)
        }
    }
    private func applicationIcon(_ application: URL) -> NSImage {
        let resolved = application.resolvingSymlinksInPath()
        if let bundle = Bundle(url: resolved), let filename = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String {
            let resource = (filename as NSString).pathExtension.isEmpty ? filename + ".icns" : filename
            if let url = bundle.resourceURL?.appendingPathComponent(resource), let image = NSImage(contentsOf: url) { return image }
        }
        return NSWorkspace.shared.icon(forFile: resolved.path)
    }
    private func profileSummary(_ source: InstalledBrowserImportSource) -> String {
        let count = sources.filter { $0.browserName == source.browserName }.count
        return count > 1 ? "\(count) browser profiles" : source.profileName
    }
    private func profileLabel(_ source: InstalledBrowserImportSource) -> String {
        let repeated = selectedProfiles.filter { $0.profileName == source.profileName }.count > 1
        return repeated ? source.profileName + " · " + source.directory.lastPathComponent : source.profileName
    }
    private func scan() {
        operation?.cancel(); let token = UUID(); generation = token
        discovering = true; importing = false; error = nil; warnings = []; receipt = nil
        operation = Task {
            let result = await InstalledBrowserDiscovery.discover()
            guard generation == token, !Task.isCancelled else { return }
            sources = result.sources; warnings = result.warnings
            for application in Set(sources.compactMap(\.applicationURL)) where applicationIcons[application] == nil {
                applicationIcons[application] = applicationIcon(application)
            }
            if !sources.contains(where: { $0.id == selectedID }) { selectedID = sources.first?.id }
            discovering = false
        }
    }
    private func startImport() {
        guard let selected, library.storageAvailable, !importing, !effectiveKinds.isEmpty else { return }
        operation?.cancel(); let token = UUID(); generation = token
        let selectedKinds = effectiveKinds
        importing = true; receipt = nil; error = nil; warnings = []
        operation = Task {
            do {
                let result = try await InstalledBrowserImportReader.preview(source: selected, kinds: selectedKinds)
                guard generation == token, !Task.isCancelled else { return }
                warnings = result.warnings
                receipt = try library.applyBrowserImport(result, kinds: selectedKinds)
                importing = false
            } catch is CancellationError { if generation == token { importing = false } }
            catch { if generation == token { importing = false; self.error = error.localizedDescription } }
        }
    }
}
#endif
