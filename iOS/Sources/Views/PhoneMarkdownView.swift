import SwiftUI
import UIKit

struct PhoneMarkdownView: View {
    var text: String
    var openLink: (URL) -> Void
    var trackTasks = false
    var body: some View {
        PhoneMarkdownBlocks(blocks: MarkdownDocument(text, trackTasks: trackTasks).blocks)
            .textSelection(.enabled).tint(.accentColor)
            .environment(\.openURL, OpenURLAction { url in
                guard let safe = MarkdownInline.safeLink(url) else { return .discarded }
                openLink(safe); return .handled
            })
    }
}

private struct PhoneMarkdownBlocks: View {
    var blocks: [MarkdownBlock]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in PhoneMarkdownBlock(block: block) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PhoneMarkdownInline: View {
    var text: String
    @Environment(\.atlasCitations) private var citations
    private var styled: AttributedString {
        var value = MarkdownInline.attributed(text, citations: citations)
        let code = value.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in code {
            value[range].font = .system(.callout, design: .monospaced)
            value[range].backgroundColor = Color.primary.opacity(0.06)
        }
        return value
    }
    var body: some View { Text(styled).lineSpacing(4).fixedSize(horizontal: false, vertical: true) }
}

private struct PhoneMarkdownBlock: View {
    var block: MarkdownBlock
    @ViewBuilder var body: some View {
        switch block {
        case .paragraph(let text): PhoneMarkdownInline(text: text)
        case .heading(let level, let text):
            PhoneMarkdownInline(text: text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let text, _):
            VStack(spacing: 0) {
                HStack {
                    Text(language ?? "Code").foregroundStyle(.secondary)
                    Spacer()
                    Button { UIPasteboard.general.string = text } label: { Label("Copy code", systemImage: "doc.on.doc") }
                        .disabled(text.isEmpty)
                }.font(.caption).padding(12)
                ScrollView(.horizontal) {
                    Text(verbatim: text.isEmpty ? " " : text).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: true, vertical: true).padding(12)
                }
            }.background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 8) {
                        Group {
                            if let checked = item.checked { WorkspaceTaskBox(item: item, checked: checked) }
                            else { Text(ordered ? "\(start + index)." : "•").monospacedDigit() }
                        }.foregroundStyle(.secondary).frame(minWidth: 20, alignment: .trailing)
                        PhoneMarkdownBlocks(blocks: item.blocks)
                    }
                }
            }
        case .quote(let blocks):
            HStack(spacing: 12) {
                Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 3)
                PhoneMarkdownBlocks(blocks: blocks).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        case .rule: Divider().padding(.vertical, 4)
        case .table(let table):
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    tableRow(table.headers, table: table, header: true)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in tableRow(row, table: table, header: false) }
                }.background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
    private func tableRow(_ cells: [String], table: MarkdownTable, header: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, value in
                PhoneMarkdownInline(text: value).font(header ? .subheadline.bold() : .subheadline)
                    .frame(width: 150, alignment: table.alignments[column] == .trailing ? .trailing : table.alignments[column] == .center ? .center : .leading)
                    .padding(10)
            }
        }.background(header ? Color.primary.opacity(0.04) : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(PhoneTheme.line).frame(height: 0.5).allowsHitTesting(false) }
    }
}
