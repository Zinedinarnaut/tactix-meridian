import SwiftUI

struct DraftWritingTools: View {
    @Binding var text: String
    var canImprove = true
    var improve: (String) -> Void
    @AppStorage(WritingPreferences.checkSpellingKey) private var checkSpelling = true
    @AppStorage(WritingPreferences.automaticCorrectionKey) private var automaticCorrection = true
    @State private var checking = false
    @State private var status: String?
    @State private var original: String?
    @State private var corrected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Writing").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 3)
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            AtlasMenuRow(icon: "textformat.abc", title: checking ? "Checking spelling…" : "Fix spelling") { fixSpelling() }
                .disabled(checking || empty)
            AtlasMenuRow(icon: "wand.and.stars", title: "Improve writing") { improve(text) }
                .disabled(checking || !canImprove || empty)
            AtlasMenuRow(icon: "text.badge.checkmark", title: "Check spelling while typing",
                         toggle: checkSpelling) { checkSpelling.toggle() }
            AtlasMenuRow(icon: "character.cursor.ibeam", title: "Correct spelling automatically",
                         toggle: automaticCorrection && checkSpelling) { automaticCorrection.toggle() }.disabled(!checkSpelling)
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let original, text == corrected {
                AtlasMenuRow(icon: "arrow.uturn.backward", title: "Undo spelling correction") {
                    text = original
                    self.original = nil
                    corrected = nil
                    status = nil
                }.font(.caption)
            }
        }
    }

    private func fixSpelling() {
        guard !checking else { return }
        let before = text
        checking = true
        Task { @MainActor in
            let result = await SpellingService().correct(before)
            defer { checking = false }
            guard text == before else { status = "Your draft changed. Check spelling again."; return }
            if result.text == before {
                status = "No confident spelling corrections found. You can also right-click a word for suggestions."
                original = nil; corrected = nil
            } else {
                original = before
                corrected = result.text
                text = result.text
                status = "Spelling corrected. Review your draft before sending."
            }
        }
    }
}
