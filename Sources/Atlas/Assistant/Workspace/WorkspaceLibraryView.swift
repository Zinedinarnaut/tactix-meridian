import SwiftUI

struct WorkspaceLibraryView: View {
    let library: WorkspaceLibrary
    var prompts: Bool
    let edit: (WorkspaceDocument) -> Void
    let insert: (String) -> Void
    @State private var query = ""
    @State private var deleting: WorkspaceDocument?
    @State private var error: String?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 13) {
            Text(prompts ? "Insert a prompt into chat. You can edit it before sending." : "Notes, reports and comparisons are encrypted in this profile on this device.")
                .font(WorkspaceStyle.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                WorkspaceSearchField(placeholder: prompts ? "Search prompts" : "Search notes and tags", query: $query)
                Button {
                    edit(WorkspaceDocument(kind: prompts ? .prompt : .note))
                } label: {
                    Label(prompts ? "New prompt" : "New note", systemImage: "plus").lineLimit(1)
                        .minimumScaleFactor(0.8)
                }.buttonStyle(WorkspaceButton(prominent: true)).disabled(library.loadError != nil)
            }
            if let failure = library.loadError {
                Text(failure).font(WorkspaceStyle.text)
                Button("Retry") { library.reload() }.buttonStyle(WorkspaceButton())
            }
            let documents = library.list(prompts: prompts, matching: query)
            let templates = WorkspaceTemplate.starters.filter { WorkspaceSearch.matches(query, in: [$0.title, $0.text]) }
            if documents.isEmpty && (templates.isEmpty || !prompts) && library.loadError == nil {
                if !query.isEmpty {
                    WorkspaceEmpty(icon: "magnifyingglass", title: "No matches", detail: "Try a shorter phrase or a different tag.")
                } else {
                    WorkspaceEmpty(icon: "book.closed", title: WorkspaceAnswers.empty,
                                   detail: "Write a note here or save an answer from chat. Citations stay attached to saved answers.")
                }
            }
            ForEach(documents) { document in
                documentRow(document)
            }
            if prompts && !templates.isEmpty {
                Text("Starter prompts").font(.headline).padding(.top, 8)
                ForEach(templates) { template in
                    HStack(alignment: .center, spacing: 12) {
                        Button { insert(template.text) } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: template.symbol).frame(width: 18, height: 19).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(template.title).font(WorkspaceStyle.text.weight(.semibold))
                                    Text(template.text.trimmingCharacters(in: .whitespacesAndNewlines))
                                        .font(WorkspaceStyle.detail).foregroundStyle(.secondary).lineLimit(3)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle()).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).help("Insert into chat")
                        WorkspaceIcon("Customize prompt", "pencil") {
                            edit(WorkspaceDocument(kind: .prompt, title: template.title, body: template.text))
                        }
                    }.workspaceCard()
                }
            }
        }
        .alert("Delete this entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { document in
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                do { try library.delete(document) } catch { handle(error) }
            }
        } message: { document in Text("“\(document.title)” will be removed from this profile.") }
        .alert(WorkspaceAnswers.updateFailed, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { }
        } message: { Text(error ?? "") }
    }

    private func documentRow(_ item: WorkspaceDocument) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button { edit(item) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: item.pinned ? "pin.fill" : item.kind.icon)
                            .foregroundStyle(item.pinned ? Color.accentColor : .secondary)
                        Text(item.kind.label).lineLimit(1)
                        Text("·")
                        Text(item.updatedAt, style: .date).lineLimit(1)
                        if !item.sources.isEmpty { Label("\(item.sources.count)", systemImage: "link") }
                    }.font(.caption).foregroundStyle(.secondary)
                    Text(item.title).font(WorkspaceStyle.text.weight(.semibold)).lineLimit(2)
                    let summary = WorkspaceSearch.snippet(item.body, query: query)
                    if summary != item.title {
                        Text(summary).font(WorkspaceStyle.detail).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !item.tagList.isEmpty {
                        Text(item.tagList.map { "#" + $0 }.joined(separator: "   ")).font(.caption)
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if prompts {
                WorkspaceIcon("Insert prompt", "arrow.up.left") { insert(item.body) }
            }
            Menu {
                Button("Edit", systemImage: "pencil") { edit(item) }
                Button(item.pinned ? "Unpin" : "Pin", systemImage: item.pinned ? "pin.slash" : "pin") {
                    var updated = item
                    updated.pinned.toggle()
                    do { try library.save(updated) } catch { handle(error) }
                }
                Button("Duplicate", systemImage: "plus.square.on.square") { edit(item.duplicate()) }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: WorkspaceStyle.height).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Entry actions")
        }.workspaceCard()
    }

    private func handle(_ failure: Error) {
        library.reload()
        error = failure.localizedDescription
    }
}

struct WorkspaceChatsView: View {
    let assistant: AssistantStore
    let open: (UUID) -> Void
    @State private var query = ""
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            WorkspaceSearchField(placeholder: "Search titles and messages", query: $query)
            let results = WorkspaceSearch.chats(assistant.conversations, matching: query)
            if results.isEmpty {
                WorkspaceEmpty(icon: query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass",
                               title: query.isEmpty ? "No saved chats" : "No matches",
                               detail: query.isEmpty ? "Chats appear here when conversation history is enabled for this profile." : "Try a different word from the conversation.")
            }
            ForEach(results) { chat in
                Button { open(chat.id) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(chat.title).font(WorkspaceStyle.text.weight(.semibold)).lineLimit(1)
                            let messages = chat.messages.filter { $0.role != .tool }
                            let match = messages.first { WorkspaceSearch.matches(query, in: [$0.content]) }
                            if let message = match ?? messages.last {
                                Text(WorkspaceSearch.snippet(message.content, query: query))
                                    .font(WorkspaceStyle.detail).foregroundStyle(.secondary).lineLimit(3)
                            }
                            HStack(spacing: 6) {
                                if let provider = chat.provider { Text(provider.title); Text("·") }
                                Text(chat.updatedAt, style: .date)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).workspaceCard()
            }
        }
    }
}

extension WorkspaceSearch {
    static func snippet(_ value: String, query: String) -> String {
        let term = query.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        var start = value.startIndex
        if !term.isEmpty, let index = value.localizedStandardRange(of: term)?.lowerBound {
            start = value.index(index, offsetBy: -42, limitedBy: value.startIndex) ?? value.startIndex
        }
        let excerpt = MarkdownDocument(String(value[start...].prefix(235))).plainText
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == value.startIndex ? "" : "…") + excerpt
    }
}
