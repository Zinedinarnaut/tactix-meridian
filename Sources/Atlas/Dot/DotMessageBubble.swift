import SwiftUI
import AppKit

@MainActor struct DotMessageBubble: View {
    let message: AssistantMessage
    let dot: DotStore
    let draft: DotDraft
    let notebook: AtlasNotebookStore
    let width: CGFloat
    @Environment(\.dotTint) private var tint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var savingNote = false
    @State private var exporting = false

    private var outgoing: Bool { message.role == .user }
    private var alignment: Alignment { outgoing ? .trailing : .leading }
    private var reading: Bool { draft.reader.messageID == message.id }
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: outgoing ? 21 : 8,
                               bottomTrailingRadius: outgoing ? 8 : 21, topTrailingRadius: 21, style: .continuous)
    }

    var body: some View {
        let compact = width < 480
        // Limit the measure on wide windows, leaving a nearly full column
        // beside a page or the cloud browser.
        let column = outgoing ? min(600, width * 0.78) : min(726, width * (compact ? 1 : 0.93))
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 14) {
                switch message.role {
                case .user:
                    plainText
                case .tool:
                    cloudOutput
                case .assistant:
                    reply
                }
            }
            // Fade thinking into the first words once. Streaming text stays
            // literal and stable while subsequent tokens extend the response.
            .animation(message.isStreaming && !reduceMotion ? .easeOut(duration: 0.15) : nil,
                       value: message.content.isEmpty)
            .font(.system(size: outgoing || compact ? 14.5 : 15.5, weight: .regular))
            .foregroundStyle(.white.opacity(outgoing ? 0.98 : 0.90))
            .padding(.horizontal, compact ? 14 : outgoing ? 17 : 21)
            .padding(.vertical, outgoing ? 11 : compact ? 14 : 18)
            .background {
                shape.fill(outgoing ? DotStyle.bubble : Color(white: 0.108))
                if outgoing { shape.fill(tint.opacity(0.19)) }
                shape.strokeBorder(outgoing ? tint.opacity(0.24) : .white.opacity(0.07), lineWidth: 0.8)
            }
            .contextMenu {
                if !message.isStreaming { contextActions }
            }
            if outgoing, let receipt = dot.receipt(for: message.id) {
                HStack(spacing: 5) {
                    if let emoji = receipt.reaction?.emoji {
                        Text(verbatim: emoji).font(.system(size: 15))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(DotStyle.bubble, in: Capsule())
                            .help("\(dot.name) reacted with \(emoji)")
                    }
                    if let date = receipt.readAt {
                        Text("Read \(date.formatted(date: .omitted, time: .shortened))")
                            .help("\(dot.name) started replying at \(date.formatted())")
                        if dot.receiptRelayed(message.id) {
                            Image(systemName: "checkmark.icloud")
                                .help("Read receipt relayed by Dot Cloud")
                        }
                    } else { Text("Sent") }
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.trailing, 5)
            }
            if message.role == .assistant && !message.isStreaming {
                replyActions
            }
        }
        .sheet(isPresented: $savingNote) {
            DotSkillNotebookSave(notebook: notebook, message: message) {
                draft.notice = "Saved a new Notebook page."
            }.preferredColorScheme(.dark)
        }
        .frame(maxWidth: max(115, column), alignment: alignment)
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private var plainText: some View {
        Text(verbatim: message.content)
            .lineSpacing(4).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var cloudOutput: some View {
        Button { draft.route = .cloud } label: {
            Label(message.contextTitle ?? "Dot Cloud", systemImage: "cloud")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(tint).lineLimit(2)
        }.buttonStyle(.plain)
        plainText
        Button("Review in Dot Cloud") { draft.route = .cloud }.buttonStyle(.plain)
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }

    @ViewBuilder private var reply: some View {
        if message.content.isEmpty && message.isStreaming {
            DotThinking(started: message.createdAt, label: dot.progress)
                .transition(reduceMotion ? .identity : .opacity)
        } else {
            if let title = message.contextTitle {
                Text(verbatim: title).font(.caption.weight(.medium)).foregroundStyle(tint).lineLimit(1)
            }
            if message.isStreaming {
                // A streaming snapshot has incomplete fences and no final list of
                // verified sources. Keep it cheap and never activate partial URLs.
                Text(verbatim: message.content).lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.identity)
                    .transition(reduceMotion ? .identity : .opacity)
            } else {
                DotReplyText(input: .init(text: message.content, citations: message.research?.sources.map(\.publicURL) ?? [],
                                          research: message.research != nil), receipt: message.research)
                    .environment(\.openURL, OpenURLAction { url in
                        guard let safe = MarkdownInline.safeLink(url) else { return .discarded }
                        if DotBrowserPolicy.allowed(safe) { draft.openBrowser(safe) }
                        else { draft.notice = "Dot’s browser only opens public HTTPS links." }
                        return .handled
                    })
            }
        }
    }

    private var replyActions: some View {
        HStack(spacing: 2) {
            DotIcon(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy response", action: copy)
                .foregroundStyle(copied ? tint : DotStyle.muted)
            DotIcon(reading ? "stop.fill" : "speaker.wave.2", reading ? "Stop reading" : "Read aloud",
                    active: reading, action: read)
                .foregroundStyle(reading ? tint : DotStyle.muted)
            DotIcon("doc.richtext", "Export PDF", action: exportPDF)
                .foregroundStyle(DotStyle.muted).disabled(exporting)
            DotIcon("bookmark", "Save to Notebook", action: save)
                .foregroundStyle(DotStyle.muted)
        }
        .padding(.leading, 3)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
    }

    @ViewBuilder private var contextActions: some View {
        Button("Copy", action: copy)
        if message.role == .assistant {
            Button("Save to Notebook", action: save)
            Button("Export PDF", action: exportPDF).disabled(exporting)
            Button(reading ? "Stop reading" : "Read aloud", action: read)
        }
        if message.role != .tool {
            Button("Use in a new message") {
                draft.text += (draft.text.isEmpty ? "" : "\n") + message.content
                draft.focused = true
            }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(message.content, forType: .string)
    }

    private func read() {
        draft.dictation.stop()
        draft.reader.toggle(message)
    }

    private func save() { savingNote = true }

    private func exportPDF() {
        guard !exporting else { return }
        exporting = true
        let note = DotSkillNotebookNote(message)
        Task {
            defer { exporting = false }
            do {
                if try await DotSkillFiles.savePDF(note.text) { draft.notice = "Saved PDF." }
            } catch { draft.notice = (error as? AssistantError)?.localizedDescription ?? "Couldn’t save that PDF." }
        }
    }
}

/// The input is immutable once a turn is saved. A row keeps its prepared
/// Markdown across layout changes, speaker activity and toolbar interaction.
struct DotReplyText: View {
    let input: PreparedMarkdown.Input
    var receipt: ResearchReceipt?
    @Environment(\.openURL) private var openURL
    @State private var prepared: PreparedMarkdown?

    var body: some View {
        Group {
            if let prepared, prepared.input == input {
                if let content = prepared.structured, let view = DotTextual.render(content) {
                    view.id(input.text)
                } else {
                    MarkdownBlocksView(blocks: prepared.blocks, expand: false)
                        .environment(\.preparedMarkdown, prepared)
                        .environment(\.dotReplyMarkdown, true)
                        .environment(\.atlasCitations, input.citations)
                        .tint(Color(red: 0.66, green: 0.82, blue: 1))
                }
            } else {
                Text(verbatim: input.text).lineSpacing(6).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .task(id: input) {
            guard prepared?.input != input, let result = try? await PreparedMarkdown.prepare(input, forDot: true, structured: DotTextual.available),
                  !Task.isCancelled else { return }
            prepared = result
        }
        if let receipt {
            Divider().opacity(0.55)
            AtlasResearchSources(receipt: receipt, citedNumbers: prepared?.input == input ? prepared?.citedNumbers ?? [] : []) {
                openURL($0)
            }
        }
    }
}
