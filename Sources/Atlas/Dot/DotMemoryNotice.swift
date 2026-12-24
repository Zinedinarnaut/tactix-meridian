import SwiftUI

/// Transient, including Undo. A forgotten note must not be copied into a receipt.
@MainActor struct DotMemoryNotice: View {
    let dot: DotStore
    let assistant: AssistantStore
    var review: (() -> Void)? = nil
    var body: some View {
        if let change = dot.memoryChange, change.saved.provider == assistant.configuration.provider,
           change.saved.credentialID == (assistant.usesGroq ? assistant.groqCredentialID : nil) {
            HStack(spacing: 9) {
                Image(systemName: "brain").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.previous == nil ? "Memory saved" : "Memory updated").fontWeight(.medium)
                    Text(verbatim: change.saved.text).lineLimit(2).foregroundStyle(.secondary)
                        .help(change.saved.text)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let review {
                    DotIcon("slider.horizontal.3", "Manage memories", action: review)
                }
                Button("Undo") { dot.undoMemoryChange(change.id) }
                    .buttonStyle(SettingsActionButtonStyle())
                DotIcon("xmark", "Dismiss") { dot.dismissMemoryChange() }
            }
            .task(id: change.id) {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled, dot.memoryChange?.id == change.id { dot.dismissMemoryChange() }
            }
            .font(.system(size: 12.5))
            .padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
