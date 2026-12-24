import SwiftUI

@MainActor struct DotMemoryControls: View {
    let dot: DotStore
    let assistant: AssistantStore
    @State private var newText = ""
    @State private var editing: UUID?
    @State private var editedText = ""
    @State private var deleting: DotMemory?
    @State private var clearing = false
    @FocusState private var editFocus: UUID?

    private var automaticDetail: String {
        if !dot.savesHistory {
            return "Automatic saving is paused while chat history is off. You can still add memories yourself."
        }
        return dot.automaticMemoryEnabled
            ? "Save useful details you share in direct chats, like your preferences and ongoing projects."
            : "Only save details you ask to remember. Existing memories still help with replies."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsToggle("Save memories automatically", detail: automaticDetail, isOn: Binding(
                get: { dot.automaticMemoryEnabled },
                set: { dot.setAutomaticMemoryEnabled($0) }
            ))
            .background(DotStyle.field, in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))

            Text("Memories are encrypted on this Mac. Direct chats with \(assistant.providerName) use relevant memories saved with this connection.")
                .font(.callout).foregroundStyle(DotStyle.muted).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                field("I prefer short answers with examples", text: $newText)
                    .accessibilityLabel("New memory for \(assistant.providerName)")
                Button("Remember") {
                    if dot.remember(newText) { newText = "" }
                }
                .buttonStyle(SettingsActionButtonStyle(prominent: true))
                .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let reason = dot.error {
                Label(reason, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Saved memories").font(.headline)
                Text("\(dot.memories.count) of 50").font(.callout).foregroundStyle(DotStyle.muted)
                Spacer()
                if !dot.memories.isEmpty {
                    Button("Forget all") { clearing = true }
                        .buttonStyle(SettingsActionButtonStyle(destructive: true))
                }
            }
            if dot.memories.isEmpty {
                Label("No saved memories yet", systemImage: "brain")
                    .foregroundStyle(DotStyle.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(dot.memories.reversed()) { item in
                            memoryRow(item)
                        }
                    }
                }
            }
        }
        .disabled(!dot.storageAvailable)
        .onChange(of: dot.memories.map(\.id)) { _, ids in
            if let editing, !ids.contains(editing) { endEdit() }
        }
        .sheet(item: $deleting) { item in
            AtlasConfirmation(title: "Forget this memory?", detail: "This removes the saved memory from this profile and leaves chat history unchanged.",
                              actionTitle: "Forget", destructive: true) { dot.forget(item.id) }
        }
        .sheet(isPresented: $clearing) {
            AtlasConfirmation(title: "Forget all saved memories?", detail: "This removes manual and automatic memories for every model in this profile. Your chats and automatic saving preference will stay as they are.",
                              actionTitle: "Forget all", destructive: true) {
                dot.forgetAllMemories()
                endEdit()
            }
        }
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text, axis: .vertical)
            .lineLimit(1...4).textFieldStyle(.plain)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(DotStyle.canvas.opacity(0.5), in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius).stroke(AtlasTheme.line).allowsHitTesting(false) }
    }

    private func memoryRow(_ item: DotMemory) -> some View {
        let active = item.provider == assistant.configuration.provider &&
            (item.provider != .groq || item.credentialID == assistant.groqCredentialID)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Label(item.isAutomatic ? "Automatic" : "Manual", systemImage: item.isAutomatic ? "sparkles" : "pencil")
                Text("·")
                Text(item.provider.title)
                if !active { Text("· Inactive") }
                Spacer()
                if editing != item.id {
                    DotIcon("pencil", "Edit memory") {
                        dot.dismissError()
                        editedText = item.text
                        editing = item.id
                    }.disabled(editing != nil)
                    DotIcon("trash", "Forget memory") { deleting = item }
                }
            }.font(.caption).foregroundStyle(DotStyle.muted)
            if editing == item.id {
                field("Edit memory", text: $editedText)
                    .focused($editFocus, equals: item.id).onAppear { editFocus = item.id }
                HStack {
                    Spacer()
                    Button("Cancel") { endEdit() }
                    Button("Save") {
                        if dot.updateMemory(item.id, text: editedText) { endEdit() }
                    }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editedText == item.text)
                }
            } else {
                Text(verbatim: item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(DotStyle.field, in: RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius))
    }

    private func endEdit() {
        editing = nil
        editedText = ""
        editFocus = nil
    }
}
