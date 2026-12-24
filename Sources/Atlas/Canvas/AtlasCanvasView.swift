import SwiftUI
import AppKit

/// The same editor is used in the page panel and the full Dot conversation.
/// The caller supplies a binding scoped to this document and profile.
@MainActor struct AtlasCanvasView: View {
    @Binding var document: CanvasDocument
    let assistantName: String
    let providerName: String
    var byteLimit: Int = 5_000
    let generate: @MainActor (CanvasEditRequest) async throws -> String
    let close: () -> Void

    @State private var selection = NSRange(location: 0, length: 0)
    @State private var command = ""
    @State private var showingActions = false
    @State private var showingExport = false
    @State private var showingRename = false
    @State private var newTitle = ""
    @State private var preview = false
    @State private var compare = false
    @State private var review: CanvasReview?
    @State private var position = 0
    @State private var task: Task<Void, Never>?
    @State private var notice: String?
    @State private var pending: Pending?
    @State private var editorHandle = CanvasEditorHandle()
    @State private var link: CanvasLink?
    @FocusState private var editingCommand: Bool

    private struct Pending: Identifiable {
        let id = UUID()
        let request: CanvasEditRequest
        let count: Int
        let provider: String
        let byteLimit: Int
    }

    private var selected: Bool { selection.length > 0 }
    private var code: Bool { document.language != nil }
    private var currentSuggestion: CanvasSuggestion? {
        guard let review, review.suggestions.indices.contains(position) else { return nil }
        return review.suggestions[position]
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { bounds in
                header(compact: bounds.size.width < 470)
            }.frame(height: 44)
            Divider()
            if !preview && !compare && review == nil && task == nil {
                CanvasFormattingToolbar(document: document, selection: selection, apply: applyFormat) { preview = true }
            } else { status }
            if compare && document.canGoBack {
                CanvasChanges(old: document.revisions[document.index - 1].text, new: document.text, code: code)
                    .id(document.current.id).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preview && !code {
                CanvasPreview(text: document.text).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                editor
            }
            if let notice {
                HStack {
                    Text(verbatim: notice).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                    ChromeButton(icon: "xmark", label: "Dismiss") { self.notice = nil }
                }.padding(.horizontal, 14).padding(.vertical, 4)
            }
            if !compare && !preview {
                if let suggestion = currentSuggestion, let review {
                    feedback(suggestion, batch: review).padding(12)
                } else {
                    composer.padding(.horizontal, 12).padding(.bottom, 12)
                }
            }
        }
        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        .background(AtlasTheme.canvas)
        .sheet(item: $link) { link in
            CanvasLinkEditor(draft: link) { draft, removing in
                do {
                    var next = document
                    let range = try draft.apply(to: &next, removing: removing)
                    try commitFormatting(next, range: range)
                } catch { notice = error.localizedDescription }
            }
        }
        .sheet(item: $pending) { item in
            let request = item.request
            let scope = request.text.isEmpty ? "your instructions" :
                request.before.isEmpty && request.after.isEmpty ? "the entire canvas and your instructions" :
                "the selection, nearby text and your instructions"
            let count = item.count == 1 ? "one request" : "\(item.count) requests"
            AtlasConfirmation(title: "\(request.label) with \(item.provider)?",
                              detail: "This sends \(scope) in \(count). You’ll review the proposed changes before applying them.",
                              actionTitle: "Continue") { run(item) }
        }
        .onDisappear { stop() }
        .onChange(of: providerName) { _, _ in stop() }
        .onChange(of: document.current.id) { _, id in
            if let review, review.revisionID != id { self.review = nil }
            if Range(selection, in: document.text) == nil { selection = NSRange(location: 0, length: 0) }
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 1) {
            Button {
                newTitle = document.title
                showingRename = true
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: document.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                }.padding(.horizontal, 5).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Rename canvas")
            .popover(isPresented: $showingRename, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Rename canvas").font(.headline)
                    TextField("Title", text: $newTitle).textFieldStyle(.plain).padding(9)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                        .onSubmit(rename)
                    HStack {
                        Spacer()
                        Button("Cancel") { showingRename = false }.buttonStyle(SettingsActionButtonStyle())
                        Button("Rename", action: rename).buttonStyle(SettingsActionButtonStyle(prominent: true))
                    }
                }.padding(14).frame(width: 265)
            }
            Spacer(minLength: 0)
            ChromeButton(icon: "chevron.left", label: "Previous version") { move(-1) }
                .disabled(!document.canGoBack)
            ChromeButton(icon: "chevron.right", label: "Next version") { move(1) }
                .disabled(!document.canGoForward)
            ChromeButton(icon: "plus.forwardslash.minus", label: "Show changes", active: compare) {
                compare.toggle()
                preview = false
            }.disabled(!document.canGoBack || task != nil || review != nil)
            if !compact {
                ChromeButton(icon: "doc.on.doc", label: "Copy canvas", action: copy)
            }
            ChromeButton(icon: compact ? "ellipsis" : "square.and.arrow.up", label: compact ? "Copy or export" : "Export") { showingExport.toggle() }
                .popover(isPresented: $showingExport, arrowEdge: .bottom) {
                    VStack(spacing: 1) {
                        if compact {
                            AtlasMenuRow(icon: "doc.on.doc", title: "Copy canvas") {
                                showingExport = false
                                copy()
                            }
                        }
                        AtlasMenuRow(icon: "doc.plaintext", title: code ? "Save code…" : "Save Markdown…") {
                            showingExport = false
                            export()
                        }
                        AtlasMenuRow(icon: "doc.richtext", title: "Save PDF…") {
                            showingExport = false
                            let source = document.text
                            Task {
                                do { _ = try await DotSkillFiles.savePDF(source) }
                                catch { notice = error.localizedDescription }
                            }
                        }
                    }.padding(6).frame(width: 198)
                }
            ChromeButton(icon: "xmark", label: "Close canvas") { stop(); close() }
        }.padding(.horizontal, 8).frame(height: 44)
    }

    private var status: some View {
        HStack(spacing: 5) {
            if compare && document.canGoBack {
                Text("Version \(document.index) → \(document.index + 1)").fontWeight(.medium)
                Spacer()
                Button("Done") { compare = false }.buttonStyle(SettingsActionButtonStyle())
            } else {
                if !code {
                    ChromeButton(icon: preview ? "pencil" : "eye", label: preview ? "Edit text" : "Preview Markdown", active: preview) {
                        preview.toggle()
                    }.disabled(task != nil || review != nil)
                }
                Text(verbatim: document.language ?? (preview ? "Preview" : "Markdown")).lineLimit(1)
                Text("·")
                Text("Version \(document.index + 1) of \(document.revisions.count)").fixedSize()
                Spacer(minLength: 2)
                Text(verbatim: document.current.label).lineLimit(1)
            }
        }.font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.leading, code || compare ? 18 : 8).padding(.trailing, 14).frame(height: 36)
            .background(AtlasTheme.line.opacity(0.3))
    }

    private var editor: some View {
        var handler: ((CanvasFormat) -> Void)?
        if review == nil, task == nil { handler = { self.applyFormat($0) } }
        return CanvasEditor(text: document.text, language: document.language, selection: $selection,
                     highlights: review?.suggestions.map(\.range) ?? [], handle: editorHandle,
                     format: handler) { text in
            if review != nil || task != nil {
                stop()
                notice = "The text changed. Previous suggestions were cleared."
            }
            document.type(text)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var composer: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: selected ? "text.cursor" : code ? "chevron.left.forwardslash.chevron.right" : "doc.text")
                Text(selected ? "Selection + nearby text" : document.text.isEmpty ? "New draft" : "Entire canvas")
                Image(systemName: "arrow.right").font(.system(size: 9))
                Text(verbatim: providerName).lineLimit(1)
                Spacer()
                if selected {
                    Button("Clear") { selection.length = 0 }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                }
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8)
            HStack(spacing: 5) {
                if task != nil {
                    ProgressView().controlSize(.small).padding(.horizontal, 8)
                    Text("\(assistantName) is editing…").lineLimit(1)
                    Spacer()
                    ChromeButton(icon: "stop.circle.fill", label: "Stop editing") { stop() }
                } else {
                    ChromeButton(icon: "wand.and.stars", label: "Canvas shortcuts", active: showingActions) {
                        showingActions.toggle()
                    }.disabled(document.text.isEmpty)
                        .popover(isPresented: $showingActions, arrowEdge: .top) {
                            CanvasActions(code: code, provider: providerName, hasSelection: selected) { action in
                                showingActions = false
                                start(action)
                            }
                        }
                    TextField(selected ? "Ask \(assistantName) to edit selection" : document.text.isEmpty ? "Ask \(assistantName) to write…" : "Ask \(assistantName) to edit",
                              text: $command, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.plain).focused($editingCommand)
                        .onKeyPress(.return) { send(); return .handled }
                    ChromeButton(icon: "arrow.up.circle.fill", label: "Request edit") { send() }
                        .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.font(.system(size: 14))
        }
        .padding(8)
        .background(AtlasTheme.chrome, in: RoundedRectangle(cornerRadius: AtlasMetrics.composerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AtlasMetrics.composerRadius)
                .stroke(editingCommand ? Color.accentColor.opacity(0.6) : AtlasTheme.line)
                .allowsHitTesting(false)
        }
    }

    private func feedback(_ suggestion: CanvasSuggestion, batch: CanvasReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: suggestion.comment).font(.system(size: 13, weight: .medium))
                    .lineLimit(4).help(suggestion.comment)
                Spacer(minLength: 2)
                if batch.suggestions.count > 1 {
                    ChromeButton(icon: "chevron.left", label: "Previous suggestion") { select(position - 1) }
                        .disabled(position == 0)
                    Text("\(position + 1)/\(batch.suggestions.count)").font(.caption.monospacedDigit())
                    ChromeButton(icon: "chevron.right", label: "Next suggestion") { select(position + 1) }
                        .disabled(position + 1 == batch.suggestions.count)
                }
            }
            CanvasChanges(old: suggestion.original, new: suggestion.replacement, code: code)
                .id(suggestion.id).frame(minHeight: 58, idealHeight: 122, maxHeight: 164)
            HStack {
                if batch.suggestions.count > 1 {
                    Button("Dismiss all") { review = nil }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Dismiss") { decide(suggestion, accept: false) }.buttonStyle(SettingsActionButtonStyle())
                Button("Apply") { decide(suggestion, accept: true) }.buttonStyle(SettingsActionButtonStyle(prominent: true))
            }
        }.padding(11)
            .background(AtlasTheme.chrome, in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))
            .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius).stroke(AtlasTheme.line).allowsHitTesting(false) }
    }

    private func start(_ action: CanvasAction) {
        guard task == nil, review == nil, pending == nil else { return }
        do {
            let request = try action.request(document: document, selection: selection)
            let count = try CanvasRevisionEngine.callCount(request, byteLimit: byteLimit)
            notice = nil
            pending = Pending(request: request, count: count, provider: providerName, byteLimit: byteLimit)
        } catch { notice = error.localizedDescription }
    }

    private func run(_ item: Pending) {
        let request = item.request
        guard task == nil, request.documentID == document.id, request.revisionID == document.current.id,
              providerName == item.provider, byteLimit == item.byteLimit else {
            notice = "The canvas or model changed. Review your request and retry."
            return
        }
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil } }
            do {
                let response = try await generate(request)
                try Task.checkCancellation()
                let batch = try CanvasReview(request: request, response: response, document: document)
                guard !batch.suggestions.isEmpty else { notice = "No changes suggested."; return }
                review = batch
                command = ""
                select(0)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func send() {
        let instruction = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        start(.init(title: document.text.isEmpty ? "Write draft" : "Requested edit", instruction: instruction))
    }

    private func select(_ index: Int) {
        guard let review, review.suggestions.indices.contains(index) else { return }
        position = index
        selection = review.suggestions[index].range
    }

    private func decide(_ suggestion: CanvasSuggestion, accept: Bool) {
        guard var batch = review else { return }
        do {
            if accept {
                var next = document
                try batch.apply(suggestion, to: &next)
                document = next
                selection = NSRange(location: suggestion.range.location, length: suggestion.replacement.utf16.count)
            } else { batch.dismiss(suggestion) }
            review = batch.suggestions.isEmpty ? nil : batch
            select(min(position, batch.suggestions.count - 1))
        } catch {
            review = nil
            notice = error.localizedDescription
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        pending = nil
        review = nil
    }

    private func move(_ delta: Int) {
        stop()
        notice = nil
        selection = .init(location: 0, length: 0)
        document.move(by: delta)
        if !document.canGoBack { compare = false }
    }

    private func applyFormat(_ format: CanvasFormat) {
        do {
            let current = editorHandle.view?.selectedRange() ?? selection
            if format == .link {
                link = try CanvasLink(document: document, selection: current)
                return
            }
            var next = document
            let result = try format.apply(to: &next, selection: current)
            try commitFormatting(next, range: result)
        } catch { notice = error.localizedDescription }
    }

    private func commitFormatting(_ next: CanvasDocument, range: NSRange) throws {
        try editorHandle.apply(from: document.text, to: next.text, selection: range, label: next.current.label)
        document = next
        selection = range
    }

    private func rename() {
        document.rename(newTitle)
        showingRename = false
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(document.text, forType: .string)
        notice = "Copied to clipboard."
    }

    private func export() {
        let extensions = ["javascript":"js", "typescript":"ts", "python":"py", "swift":"swift",
                          "rust":"rs", "java":"java", "c++":"cpp", "php":"php", "go":"go",
                          "ruby":"rb", "html":"html", "css":"css", "json":"json", "sql":"sql",
                          "bash":"sh", "sh":"sh", "js":"js", "ts":"ts", "py":"py", "c":"c"]
        let suffix = document.language.map { extensions[$0.lowercased()] ?? "txt" } ?? "md"
        let panel = NSSavePanel()
        let source = document.text
        panel.nameFieldStringValue = document.title.replacingOccurrences(of: "/", with: "-") + "." + suffix
        panel.begin { result in
            guard result == .OK, let url = panel.url, url.isFileURL else { return }
            do { try source.write(to: url, atomically: true, encoding: .utf8) }
            catch { notice = "Unable to save the canvas. \(error.localizedDescription)" }
        }
    }
}

private struct CanvasPreview: View {
    let text: String
    @State private var ready: PreparedMarkdown?

    var body: some View {
        ScrollView {
            if let ready, ready.input.text == text {
                MarkdownBlocksView(blocks: ready.blocks).environment(\.preparedMarkdown, ready)
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    .textSelection(.enabled).padding(22)
            } else { ProgressView().controlSize(.small).padding() }
        }
        .task(id: text) {
            if let parsed = try? await PreparedMarkdown.prepare(.init(text: text, citations: [])),
               !Task.isCancelled { ready = parsed }
        }
    }
}
