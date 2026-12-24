import SwiftUI

struct WorkspaceEditor: View {
    let library: WorkspaceLibrary
    let initial: WorkspaceDocument
    let openLink: (URL) -> Void
    let didSave: (WorkspaceDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorkspaceDocument
    @State private var preview: Bool
    @State private var problem: String?
    @State private var discard = false
    @State private var conflict = false
    @State private var openedLink = false
    @State private var addingTask = false
    @State private var taskName = ""

    init(library: WorkspaceLibrary, initial: WorkspaceDocument, openLink: @escaping (URL) -> Void,
         didSave: @escaping (WorkspaceDocument) -> Void) {
        self.library = library
        self.initial = initial
        self.openLink = openLink
        self.didSave = didSave
        _draft = State(initialValue: initial)
        _preview = State(initialValue: initial.revision != nil && initial.kind != .prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WorkspaceIcon("Close editor", "xmark") { if draft != initial { discard = true } else { dismiss() } }
                    .keyboardShortcut(.cancelAction)
                Text(initial.kind.label).font(.headline)
                Spacer(minLength: 0)
                WorkspaceDocumentActions(document: draft).disabled(draft.body.isEmpty)
                Button("Save") { save(draft) }.buttonStyle(WorkspaceButton(prominent: true))
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (draft.revision != nil && draft == initial))
            }
            if let problem {
                Text(problem).font(WorkspaceStyle.detail).foregroundStyle(.red)
                if conflict {
                    Button("Save a copy") { save(draft.duplicate()) }.buttonStyle(WorkspaceButton())
                }
            }
            if openedLink {
                Label("Opened in a new tab", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            }
            if preview {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(draft.title.isEmpty ? "Untitled" : draft.title).font(.title2.weight(.semibold))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if !draft.tagList.isEmpty {
                            Text(draft.tagList.map { "#" + $0 }.joined(separator: "   ")).font(.caption).foregroundStyle(.secondary)
                        }
                        WorkspaceMarkdown(text: draft.body, sources: draft.sources, openLink: visit,
                                          toggle: { location in location.toggle(in: &draft.body) })
                        if !draft.sources.isEmpty {
                            Divider()
                            WorkspaceReferences(sources: draft.sources, openLink: visit)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                TextField("Title", text: $draft.title).textFieldStyle(.plain)
                    .font(.title2.weight(.semibold)).accessibilityLabel("Title")
                TextField("Tags, separated by commas", text: $draft.tags).workspaceField()
                TextEditor(text: $draft.body).font(WorkspaceStyle.text).scrollContentBackground(.hidden)
                    .accessibilityLabel(initial.kind == .prompt ? "Prompt text" : "Markdown text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        if draft.body.isEmpty {
                            Text(initial.kind == .prompt ? "Write a reusable prompt…" : "Write a note in Markdown…")
                                .font(WorkspaceStyle.text).foregroundStyle(.secondary).padding(.top, 7).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            }
            Divider()
            HStack {
                Button { preview.toggle() } label: {
                    Label(preview ? "Edit" : "Preview", systemImage: preview ? "pencil" : "eye")
                }.buttonStyle(WorkspaceButton()).disabled(draft.body.isEmpty && !preview)
                Spacer()
                if !draft.sources.isEmpty { Label("\(draft.sources.count)", systemImage: "link").font(.caption) }
                if draft.kind != .prompt {
                    WorkspaceIcon("Add a task", "checklist") { taskName = ""; addingTask = true }
                }
                WorkspaceIcon(draft.pinned ? "Unpin" : "Pin", draft.pinned ? "pin.fill" : "pin") { draft.pinned.toggle() }
            }
        }.padding(WorkspaceStyle.gutter)
            .background(WorkspaceStyle.canvas)
            #if os(macOS)
            .frame(width: 600, height: 505)
            #endif
            .interactiveDismissDisabled(draft != initial)
            .alert("Add a task", isPresented: $addingTask) {
                TextField("Task", text: $taskName)
                Button("Cancel", role: .cancel) { }
                Button("Add") {
                    let text = taskName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    if !draft.body.isEmpty && !draft.body.hasSuffix("\n") { draft.body += "\n" }
                    draft.body += "- [ ] " + text
                    preview = true
                }.disabled(taskName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Discard edits?", isPresented: $discard) {
                Button("Keep editing", role: .cancel) { }
                Button("Discard", role: .destructive) { dismiss() }
            }
    }

    private func visit(_ url: URL) {
        openLink(url)
        openedLink = true
    }

    private func save(_ value: WorkspaceDocument) {
        do {
            let saved = try library.save(value)
            didSave(saved)
            dismiss()
        } catch WorkspaceLibraryError.conflict {
            conflict = true
            problem = WorkspaceLibraryError.conflict.localizedDescription
        } catch { problem = error.localizedDescription }
    }
}
