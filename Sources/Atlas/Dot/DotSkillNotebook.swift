import SwiftUI

/// A snapshot of exactly the text reviewed for one message. No source URL,
/// image, formatting runs or reference to the vault travels with the excerpt.
struct DotSkillNotebookExcerpt: Equatable {
    let pageID: UUID
    let title: String
    let text: String
    let shortened: Bool

    init(_ page: NotebookPage) {
        pageID = page.id
        let label = page.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = AppleTextBudget.prefix(label.isEmpty ? "Untitled page" : label, bytes: 180)
        text = AppleTextBudget.prefix(page.body.text, bytes: 6_000 - title.utf8.count)
        shortened = title.utf8.count < label.utf8.count || text.utf8.count < page.body.text.utf8.count
    }

    @MainActor func problem(in notebook: AtlasNotebookStore) -> String? {
        guard notebook.vaultState == .ready,
              let current = notebook.pages.first(where: { $0.id == pageID }),
              Self(current) == self else { return "This page changed. Select it again to review the text." }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Choose a page with text."
        }
        guard !AtlasSearchQuery.looksSensitive(title + "\n" + text) else {
            return "This excerpt may contain a password or key. Choose another page."
        }
        return nil
    }
}

@MainActor struct DotSkillNotebookPicker: View {
    let notebook: AtlasNotebookStore
    let attach: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dotTint) private var tint
    @State private var query = ""
    @State private var preview: DotSkillNotebookExcerpt?

    var body: some View {
        let problem = preview?.problem(in: notebook)
        VStack(alignment: .leading, spacing: 14) {
            Label("Attach from Notebook", systemImage: "book.closed").font(.title2.weight(.semibold))
            if let issue = notebook.vaultState.message ?? (notebook.pages.isEmpty ? notebook.errorMessage : nil) {
                Text(verbatim: issue).foregroundStyle(.secondary)
                Spacer()
            } else if let preview {
                Text(verbatim: preview.title).font(.headline)
                DotNotePreview(text: preview.text)
                Text(problem ?? (preview.shortened
                     ? "Long page. Only the title and excerpt shown here will be attached."
                     : "Only this title and text will be attached to your next message."))
                    .foregroundStyle(DotStyle.muted)
            } else {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(DotStyle.muted)
                    TextField("Search Notebook", text: $query).textFieldStyle(.plain)
                }.padding(10).background(DotStyle.field, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                let results = notebook.matches(query, bookmarksOnly: false)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if results.isEmpty {
                            Text("No matching pages").foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(results) { page in
                            AtlasMenuRow(icon: page.saved ? "bookmark" : "doc.text", title: page.name,
                                         disclosure: "chevron.right") {
                                preview = DotSkillNotebookExcerpt(page)
                            }.lineLimit(2)
                        }
                    }
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let preview, notebook.vaultState == .ready {
                    Button("Back") { self.preview = nil }
                    Button("Attach once") {
                        guard preview.problem(in: notebook) == nil else { return }
                        attach(preview.title, preview.text)
                        dismiss()
                    }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(problem != nil)
                }
            }
        }
        .buttonStyle(SettingsActionButtonStyle()).padding(22).frame(width: 466, height: 422)
        .background(DotStyle.bubble).tint(tint).preferredColorScheme(.dark)
        .onAppear { notebook.load() }
    }
}

struct DotSkillNotebookNote {
    let title: String
    let text: String

    init(_ message: AssistantMessage) {
        let plain = MarkdownDocument(message.content).plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        title = String(plain.prefix(72).prefix(while: { !$0.isNewline }))
        let links = (message.research?.sources ?? []).enumerated().compactMap { index, source in
            source.publicURL.map { "[\(index + 1)] \($0.absoluteString)" }
        }
        text = links.isEmpty ? plain : plain + "\n\n" + links.joined(separator: "\n")
    }
}

@MainActor struct DotSkillNotebookSave: View {
    let notebook: AtlasNotebookStore
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dotTint) private var tint
    @State private var title: String
    @State private var error: String?
    private let text: String

    init(notebook: AtlasNotebookStore, message: AssistantMessage, saved: @escaping () -> Void) {
        self.notebook = notebook
        self.saved = saved
        let note = DotSkillNotebookNote(message)
        _title = State(initialValue: note.title)
        text = note.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("New Notebook page", systemImage: "book.closed").font(.title2.weight(.semibold))
            TextField("Untitled page", text: $title).font(.headline).textFieldStyle(.plain)
                .padding(10).background(DotStyle.field, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .onChange(of: title) { _, value in title = String(value.prefix(180)) }
            DotNotePreview(text: text)
            if let issue = error ?? notebook.vaultState.message {
                Text(verbatim: issue).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save new page") {
                    guard notebook.appendPage(title: title, text: text) else {
                        error = notebook.errorMessage ?? "Couldn’t save to Notebook."
                        return
                    }
                    saved()
                    dismiss()
                }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(text.isEmpty || notebook.vaultState != .ready)
            }
        }
        .buttonStyle(SettingsActionButtonStyle()).padding(22).frame(width: 466, height: 422)
        .background(DotStyle.bubble).tint(tint).preferredColorScheme(.dark)
    }
}

private struct DotNotePreview: View {
    let text: String
    var body: some View {
        ScrollView {
            Text(verbatim: text).textSelection(.enabled).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.background(DotStyle.canvas.opacity(0.48), in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))
    }
}
