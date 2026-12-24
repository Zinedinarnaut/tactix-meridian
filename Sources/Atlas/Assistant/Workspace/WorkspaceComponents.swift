import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceStyle {
    #if os(macOS)
    static let canvas = AtlasTheme.canvas
    static let gutter: CGFloat = 26
    static let height: CGFloat = 34
    static let text: Font = .system(size: 13)
    static let detail: Font = .system(size: 12)
    #else
    static let canvas = PhoneTheme.canvas
    static let gutter: CGFloat = 18
    static let height: CGFloat = 44
    static let text: Font = .body
    static let detail: Font = .subheadline
    #endif
    static let edge = Color.primary.opacity(0.11)
    static let surface = Color.primary.opacity(0.043)
}

struct WorkspaceButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let background = prominent ? Color.primary : WorkspaceStyle.surface
        let foreground: Color = prominent ? (scheme == .dark ? .black : .white) : .primary
        configuration.label
            .font(WorkspaceStyle.text.weight(.medium))
            .padding(.horizontal, 14).frame(minHeight: WorkspaceStyle.height)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .contentShape(Capsule())
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.66 : 1)
    }
}

struct WorkspaceIcon: View {
    let title: String
    let icon: String
    let action: () -> Void

    init(_ title: String, _ icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: WorkspaceStyle.height, height: WorkspaceStyle.height)
                .background(WorkspaceStyle.surface, in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

extension View {
    func workspaceCard(selected: Bool = false, padding: CGFloat = 15) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.045) : WorkspaceStyle.canvas, in: shape)
            .overlay { shape.strokeBorder(selected ? Color.accentColor.opacity(0.45) : WorkspaceStyle.edge, lineWidth: 1) }
    }

    func workspaceField() -> some View {
        textFieldStyle(.plain).font(WorkspaceStyle.text)
            .padding(.horizontal, 13).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: WorkspaceStyle.height, alignment: .leading)
            .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

struct WorkspaceSearchField: View {
    var placeholder: String
    @Binding var query: String
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $query).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.workspaceField()
    }
}

struct WorkspaceEmpty: View {
    var icon: String
    var title: String
    var detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 25, weight: .light))
                .frame(width: 54, height: 54).background(WorkspaceStyle.surface, in: Circle()).padding(.bottom, 4)
            Text(title).font(.headline)
            Text(detail).font(WorkspaceStyle.text).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340)
        }.frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.vertical, 38)
    }
}

private enum WorkspaceTaskActionKey: EnvironmentKey {
    static let defaultValue: ((MarkdownTaskLocation) -> Void)? = nil
}

private extension EnvironmentValues {
    var workspaceTaskAction: ((MarkdownTaskLocation) -> Void)? {
        get { self[WorkspaceTaskActionKey.self] }
        set { self[WorkspaceTaskActionKey.self] = newValue }
    }
}

struct WorkspaceTaskBox: View {
    var item: MarkdownListItem
    var checked: Bool
    @Environment(\.workspaceTaskAction) private var toggle
    private var symbol: some View {
        Image(systemName: checked ? "checkmark.square.fill" : "square")
            .foregroundStyle(checked ? Color.accentColor : .secondary)
    }
    var body: some View {
        if let toggle, let task = item.task {
            Button { toggle(task) } label: {
                symbol.imageScale(.large).padding(8).contentShape(Rectangle()).padding(-6)
            }.buttonStyle(.plain)
                .accessibilityLabel(checked ? "Mark incomplete" : "Mark complete")
                .accessibilityValue(String(task.markerAndText.dropFirst(3).prefix(90)))
        } else {
            symbol.accessibilityLabel(checked ? "Completed task" : "Incomplete task")
        }
    }
}

struct WorkspaceMarkdown: View {
    var text: String
    var sources: [ResearchSource] = []
    let openLink: (URL) -> Void
    var toggle: ((MarkdownTaskLocation) -> Void)? = nil
    var body: some View {
        Group {
            #if os(macOS)
            MarkdownBlocksView(blocks: MarkdownDocument(text, trackTasks: toggle != nil).blocks)
                .font(WorkspaceStyle.text).textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard let safe = MarkdownInline.safeLink(url) else { return .discarded }
                    openLink(safe)
                    return .handled
                })
            #else
            PhoneMarkdownView(text: text, openLink: openLink, trackTasks: toggle != nil)
            #endif
        }.environment(\.atlasCitations, sources.map(\.publicURL))
            .environment(\.workspaceTaskAction, toggle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkspaceReferences: View {
    let sources: [ResearchSource]
    var evidence: [WorkspaceSource] = []
    let openLink: (URL) -> Void

    var body: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sources").font(.headline)
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    if let url = source.publicURL {
                        Button { openLink(url) } label: {
                            HStack(spacing: 10) {
                                Text("\(index + 1)").font(.caption.weight(.semibold))
                                    .frame(width: 24, height: 24).background(WorkspaceStyle.surface, in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.title).font(WorkspaceStyle.text.weight(.medium)).lineLimit(2)
                                    let badge = evidence.indices.contains(index) ? " · " + evidence[index].badge : ""
                                    Text((url.host ?? "") + badge).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 42).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Open source in a new tab")
                    }
                }
            }
        }
    }
}

private struct WorkspaceFile: FileDocument {
    static var readableContentTypes: [UTType] { [Self.markdown] }
    static let markdown = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
    let data: Data
    init(_ content: String) { data = Data(content.utf8) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct WorkspaceDocumentActions: View {
    var document: WorkspaceDocument
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var copied = false
    var body: some View {
        HStack(spacing: 7) {
            WorkspaceIcon(copied ? "Copied" : "Copy Markdown", copied ? "checkmark" : "doc.on.doc") {
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(document.markdown, forType: .string)
                #else
                UIPasteboard.general.string = document.markdown
                #endif
                copied = true
            }.task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
            WorkspaceIcon("Export Markdown file", "square.and.arrow.up") { exporting = true }
                .fileExporter(isPresented: $exporting, document: exporting ? WorkspaceFile(document.markdown) : nil,
                              contentType: WorkspaceFile.markdown, defaultFilename: document.exportName) { result in
                    if case .failure = result { exportFailed = true }
                }
                .alert("Couldn’t export the file", isPresented: $exportFailed) { Button("OK") {} }
        }
    }
}
