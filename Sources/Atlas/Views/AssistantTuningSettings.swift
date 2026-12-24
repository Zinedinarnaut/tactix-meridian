import SwiftUI

@MainActor
struct AssistantTuningSettings: View {
    let assistant: AssistantStore

    var body: some View {
        SettingsSection("Replies") {
            if assistant.storageAvailable {
                AssistantReplyEditor(assistant: assistant, provider: assistant.configuration.provider)
                    .id(assistant.configuration.provider)
            } else {
                SettingsNote("Unlock this profile to customize replies.", icon: "lock")
            }
        }
    }
}

private struct AssistantReplyEditor: View {
    let assistant: AssistantStore
    let provider: AssistantProvider
    @State private var error: String?
    @State private var justSaved = false

    private var draft: AssistantStore.ReplyDraft? { assistant.replyDraft(for: provider) }
    private var saved: AssistantReplySettings { draft?.original ?? assistant.configuration.currentReplies }
    private var edited: AssistantReplySettings { draft?.edited ?? saved }
    private var conflict: Bool { saved != assistant.configuration.currentReplies }
    private var issue: String? {
        if conflict { return "Preferences changed in another window. Cancel to load the latest version." }
        return edited.validationIssue ?? error
    }
    private var edit: Binding<AssistantReplySettings> {
        Binding(get: { edited }, set: { value in
            assistant.editReplies(value, for: provider)
            error = nil
            justSaved = false
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow("Answer length") {
                SettingsChoicePicker(title: "Answer length", selection: edit.length,
                    choices: AssistantReplySettings.Length.allCases.map { SettingsChoice($0.rawValue, value: $0) })
            }
            Divider().padding(.horizontal, 14)
            SettingsRow("Style") {
                SettingsChoicePicker(title: "Style", selection: edit.style,
                    choices: AssistantReplySettings.Style.allCases.map { SettingsChoice($0.rawValue, value: $0) })
            }
            Divider().padding(.horizontal, 14)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Custom instructions").font(.system(size: 13))
                    Spacer()
                    if edited.instructions.utf8.count >= AssistantReplySettings.maximumBytes * 9 / 10 {
                        Text("\(edited.instructions.utf8.count) / \(AssistantReplySettings.maximumBytes) bytes")
                            .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                    }
                }
                TextField("Use Australian spelling and metric units. Show code in Swift.", text: edit.instructions, axis: .vertical)
                    .lineLimit(2...6).textFieldStyle(.plain).font(.system(size: 12.5))
                    .accessibilityLabel("Custom instructions")
                    .padding(10).background(AtlasTheme.canvas, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(AtlasTheme.line).allowsHitTesting(false) }
                Label(provider == .groq
                    ? "Shared with the cloud during chats. Leave out sensitive details."
                    : "Stays on this Mac. Cloud replies use separate preferences.", systemImage: provider == .groq ? "cloud" : "lock")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let issue {
                    Text(issue).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Use defaults") { edit.wrappedValue = .init() }
                        .buttonStyle(SettingsActionButtonStyle()).disabled(edited == .init())
                    Spacer()
                    if draft != nil {
                        Button("Cancel") {
                            assistant.discardReplyDrafts(for: provider)
                            error = nil
                            justSaved = false
                        }.buttonStyle(SettingsActionButtonStyle())
                    } else if justSaved {
                        Label("Saved", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Save", action: save)
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(draft == nil || edited.validationIssue != nil || conflict)
                }.padding(.top, 4)
            }.padding(14)
        }
    }

    private func save() {
        do {
            try assistant.saveReplySettings(edited, for: provider, replacing: saved)
            error = nil
            justSaved = true
        } catch { self.error = error.localizedDescription }
    }
}
