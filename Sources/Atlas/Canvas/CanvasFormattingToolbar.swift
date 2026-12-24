import SwiftUI

struct CanvasFormattingToolbar: View {
    let document: CanvasDocument
    let selection: NSRange
    let apply: (CanvasFormat) -> Void
    let preview: () -> Void
    @State private var choosingStyle = false
    @State private var showingMore = false
    @State private var hovering = false

    private let paragraphs: [CanvasFormat] = [.body, .title, .heading, .subheading]
    private let tools: [CanvasFormat] = [.bold, .italic, .strike, .link, .code, .list, .numbered, .quote, .task, .indent, .outdent]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                if let language = document.language {
                    Text(verbatim: language).lineLimit(1).font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary).padding(.horizontal, 10)
                    divider
                    tool(.outdent)
                    tool(.indent)
                    if CanvasFormat.commentPrefix(language) != nil { tool(.comment) }
                    Spacer(minLength: 0)
                    version
                } else {
                    writing(width: geometry.size.width)
                }
            }.padding(.horizontal, 7).frame(height: 40)
        }
        .frame(height: 40)
        .background(AtlasTheme.line.opacity(0.34))
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private func writing(width: CGFloat) -> some View {
        let active = CanvasFormat.active(document.text, selection: selection)
        let current = paragraphs.first(where: { active.contains($0) }) ?? .body
        let compact = width < 455
        let count = max(4, min(tools.count, Int((width - (compact ? 153 : 218)) / 33)))
        Button { choosingStyle.toggle() } label: {
            HStack(spacing: 7) {
                Text(compact ? (current == .body ? "Aa" : "H" + String(current.rawValue.suffix(1))) : current.rawValue)
                    .font(.system(size: compact ? 14 : 12, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .frame(width: compact ? 48 : 103, height: 30)
            .background(Color.primary.opacity(hovering || choosingStyle ? 0.07 : 0), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Paragraph style").accessibilityLabel("Paragraph style").accessibilityValue(current.rawValue)
        .onHover { hovering = $0 }
        .popover(isPresented: $choosingStyle, arrowEdge: .bottom) {
            VStack(spacing: 1) {
                ForEach(paragraphs, id: \.self) { item in
                    AtlasMenuRow(icon: item.icon, title: item.rawValue, checked: item == current) {
                        choosingStyle = false
                        apply(item)
                    }.help(item.help)
                }
            }.padding(6).frame(width: 192)
        }
        divider
        ForEach(tools.prefix(count), id: \.self) { item in
            if item == .list { divider }
            tool(item, active: active.contains(item))
        }
        if count < tools.count {
            ChromeButton(icon: "ellipsis", label: "More formatting", active: showingMore) { showingMore.toggle() }
                .popover(isPresented: $showingMore, arrowEdge: .bottom) {
                    VStack(spacing: 1) {
                        ForEach(tools.dropFirst(count), id: \.self) { item in
                            AtlasMenuRow(icon: item.icon, title: item.rawValue, checked: active.contains(item)) {
                                showingMore = false
                                apply(item)
                            }.help(item.help)
                        }
                    }.padding(6).frame(width: 184)
                }
        }
        Spacer(minLength: 0)
        if width >= 680 { version }
        ChromeButton(icon: "eye", label: "Preview Markdown") { preview() }
    }

    private var divider: some View { Divider().frame(height: 16).padding(.horizontal, 4) }
    private var version: some View {
        Text("v\(document.index + 1) / \(document.revisions.count)").font(.caption.monospacedDigit())
            .foregroundStyle(.secondary).padding(.trailing, 7).help(document.current.label)
    }
    private func tool(_ item: CanvasFormat, active: Bool = false) -> some View {
        ChromeButton(icon: item.icon, label: item.help, active: active) { apply(item) }
            .accessibilityLabel(item.rawValue).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct CanvasLinkEditor: View {
    @State var draft: CanvasLink
    let save: (CanvasLink, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusURL: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.existing ? "Edit link" : "Insert link").font(.title3.weight(.semibold))
            entry("Display text", "Link text", text: $draft.title)
            entry("Address", "https://example.com", text: $draft.url).focused($focusURL)
            if !draft.url.isEmpty && !draft.valid {
                Text("Use a valid HTTP or HTTPS address and a single line of text without brackets.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if draft.existing {
                    Button("Remove") { finish(remove: true) }.buttonStyle(SettingsActionButtonStyle(destructive: true))
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(SettingsActionButtonStyle()).keyboardShortcut(.cancelAction)
                Button(draft.existing ? "Update" : "Insert") { finish(remove: false) }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(!draft.valid).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 338).onAppear { focusURL = !draft.title.isEmpty }
    }

    private func entry(_ label: String, _ placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            TextField(placeholder, text: text).textFieldStyle(.plain).padding(9)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
        }
    }

    private func finish(remove: Bool) {
        dismiss()
        save(draft, remove)
    }
}
