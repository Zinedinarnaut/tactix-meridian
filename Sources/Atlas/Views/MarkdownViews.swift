import SwiftUI
import AppKit

struct AssistantMessageBody: View {
    var text: String
    var store: BrowserStore
    var body: some View {
        MarkdownBlocksView(blocks: MarkdownDocument(text).blocks)
            .font(.system(size: 13))
            .textSelection(.enabled)
            .tint(.accentColor)
            .environment(\.openURL, OpenURLAction { url in
                guard let safe = MarkdownInline.safeLink(url) else { return .discarded }
                store.newTab(url: safe.absoluteString)
                return .handled
            })
    }
}

struct MarkdownBlocksView: View {
    var blocks: [MarkdownBlock]
    var expand = true
    @Environment(\.dotReplyMarkdown) private var dot
    var body: some View {
        VStack(alignment: .leading, spacing: dot ? (expand ? 9 : 15) : 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }.frame(maxWidth: expand ? .infinity : nil, alignment: .leading)
    }
}

private struct DotReplyMarkdown: EnvironmentKey {
    static let defaultValue = false
}
private struct PreparedMarkdownKey: EnvironmentKey {
    static let defaultValue: PreparedMarkdown? = nil
}
extension EnvironmentValues {
    var preparedMarkdown: PreparedMarkdown? {
        get { self[PreparedMarkdownKey.self] }
        set { self[PreparedMarkdownKey.self] = newValue }
    }
    var dotReplyMarkdown: Bool {
        get { self[DotReplyMarkdown.self] }
        set { self[DotReplyMarkdown.self] = newValue }
    }
}
private struct MarkdownInlineText: View {
    @Environment(\.dotReplyMarkdown) private var dot
    @Environment(\.preparedMarkdown) private var prepared
    var text: String
    @Environment(\.atlasCitations) private var citations
    private var styled: AttributedString {
        var attributed = prepared?.inline(text, citations: citations) ?? MarkdownInline.attributed(text, citations: citations)
        if dot {
            let actions = attributed.runs.filter { $0.link != nil }
            for run in actions {
                if let number = run[DotInlineCitations.Number.self] {
                    attributed[run.range].font = .system(size: number <= 20 ? 19 : 12, weight: .semibold, design: .rounded)
                    if number > 20 { attributed[run.range].baselineOffset = 3 }
                } else {
                    attributed[run.range].underlineStyle = .single
                }
            }
        }
        let code = attributed.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in code {
            attributed[range].font = .system(size: dot ? 13 : 12, design: .monospaced)
            attributed[range].backgroundColor = Color.primary.opacity(dot ? 0.095 : 0.055)
        }
        return attributed
    }
    var body: some View {
        Text(styled).lineSpacing(dot ? 6 : 4).fixedSize(horizontal: false, vertical: true)
    }
}

private struct MarkdownBlockView: View {
    var block: MarkdownBlock
    @Environment(\.dotReplyMarkdown) private var dot
    @ViewBuilder var body: some View {
        switch block {
        case .paragraph(let text):
            MarkdownInlineText(text: text)
        case .heading(let level, let text):
            MarkdownInlineText(text: text)
                .font(.system(size: CGFloat(max(dot ? 16 : 14, 24 - level * 2)), weight: .semibold))
                .padding(.top, level <= 2 ? 3 : 1)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let text, _):
            MarkdownCodeView(language: language, text: text)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: dot ? 10 : 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 8) {
                        Group {
                            if let checked = item.checked {
                                WorkspaceTaskBox(item: item, checked: checked)
                            } else {
                                Text(ordered ? "\(start + index)." : "•").monospacedDigit().foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }.frame(minWidth: 18, alignment: .trailing).padding(.top, 2)
                        if item.blocks.isEmpty { Text(" ") }
                        else { MarkdownBlocksView(blocks: item.blocks) }
                    }
                }
            }
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(Color.secondary.opacity(dot ? 0.75 : 0.35)).frame(width: dot ? 3 : 2)
                MarkdownBlocksView(blocks: blocks).foregroundStyle(dot ? Color.white.opacity(0.8) : Color.secondary)
            }.fixedSize(horizontal: false, vertical: true)
                .padding(dot ? 11 : 0)
                .background(Color.primary.opacity(dot ? 0.045 : 0), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .padding(.vertical, dot ? 0 : 2)
        case .rule:
            Rectangle().fill(AtlasTheme.line).frame(height: 1).padding(.vertical, 5).accessibilityHidden(true)
        case .table(let table):
            MarkdownTableView(table: table)
        }
    }
}

private struct MarkdownCodeView: View {
    var language: String?
    var text: String
    @Environment(\.dotReplyMarkdown) private var dot
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Code").font(.system(size: dot ? 12 : 11, weight: .medium))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(minLength: 10)
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: dot ? 12 : 11)).fixedSize()
                }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(text.isEmpty).help("Copy code without Markdown fences")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { copied = false }
                }
            }.padding(.horizontal, 11).frame(height: AtlasMetrics.controlHeight)
                .background(Color.primary.opacity(0.035))
            ScrollView(.horizontal) {
                Text(verbatim: text.isEmpty ? " " : text)
                    .font(.system(size: dot ? 13 : 12, design: .monospaced)).lineSpacing(dot ? 5 : 3)
                    .textSelection(.enabled).fixedSize(horizontal: true, vertical: true).padding(dot ? 14 : 11)
            }
        }.background(dot ? DotStyle.canvas : AtlasTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .clipShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) }
    }
}

private struct MarkdownTableView: View {
    private let table: MarkdownTable
    private let widths: [CGFloat]
    @Environment(\.dotReplyMarkdown) private var dot
    @State private var available: CGFloat = 0

    init(table: MarkdownTable) {
        self.table = table
        // Size each column once. Re-scanning all rows for every cell made long
        // comparison tables quadratic during layout.
        var longest = table.headers.map(\.count)
        for row in table.rows {
            for (column, text) in row.enumerated() where longest.indices.contains(column) {
                longest[column] = max(longest[column], text.count)
            }
        }
        widths = longest.map { CGFloat(min(230, max(100, $0 * 7 + 20))) }
    }
    private func alignment(_ column: Int) -> Alignment {
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
    var body: some View {
        let extra = max(0, available - widths.reduce(0, +)) / CGFloat(max(1, widths.count))
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                row(table.headers, header: true, extra: extra)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in row(cells, header: false, extra: extra) }
            }
            .background(AtlasTheme.canvas.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(AtlasTheme.line, lineWidth: 1).allowsHitTesting(false) }
        }
        .onGeometryChange(for: CGFloat.self) { dot ? $0.size.width.rounded(.down) : 0 } action: { available = $0 }
    }
    private func row(_ cells: [String], header: Bool, extra: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, value in
                MarkdownInlineText(text: value)
                    .font(.system(size: dot ? 13.5 : 12, weight: header ? .semibold : .regular))
                    .frame(width: widths[column] + extra - 20, alignment: alignment(column))
                    .padding(.horizontal, 10).padding(.vertical, dot ? 10 : 8)
            }
        }.background(header ? Color.primary.opacity(dot ? 0.085 : 0.04) : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: 0.5).allowsHitTesting(false) }
    }
}
