import SwiftUI

/// Model shortcuts describe an editing operation. No generated output can
/// start an action, run a program or write a file.
struct CanvasAction {
    let title: String
    let instruction: String
    var review = false
    var targetLanguage: String?

    func request(document: CanvasDocument, selection: NSRange) throws -> CanvasEditRequest {
        try CanvasEditRequest(document: document, selection: selection, instruction: instruction,
                              label: title, review: review, targetLanguage: targetLanguage,
                              wholeDocument: targetLanguage != nil)
    }
}

struct CanvasActions: View {
    let code: Bool
    let provider: String
    let hasSelection: Bool
    let choose: (CanvasAction) -> Void
    @State private var page: Page = .shortcuts

    private enum Page: String {
        case shortcuts = "Shortcuts"
        case length = "Adjust length"
        case level = "Reading level"
        case language = "Port to a language"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                if page != .shortcuts {
                    ChromeButton(icon: "chevron.left", label: "Back to shortcuts") { page = .shortcuts }
                }
                Text(page.rawValue).font(.system(size: 14, weight: .semibold))
            }.padding(.horizontal, page == .shortcuts ? 11 : 0).frame(height: 32)
            Divider().padding(.vertical, 4)
            switch page {
            case .shortcuts:
                if code { coding } else { writing }
            case .length:
                ForEach(["Much shorter", "Shorter", "Longer", "Much longer"], id: \.self) { size in
                    row(size.hasSuffix("shorter") || size == "Shorter" ? "text.alignleft" : "text.justify", size,
                        "Make the text \(size.lowercased()) without changing its meaning, tone or factual claims.")
                }
            case .level:
                ForEach(["Kindergarten", "Primary school", "Middle school", "High school", "College", "Graduate school"], id: \.self) { level in
                    row("book", level, "Rewrite for a \(level.lowercased()) reading level. Preserve the facts and purpose.")
                }
            case .language:
                ForEach(["JavaScript", "TypeScript", "Python", "Swift", "Rust", "Java", "C++", "PHP", "Go"], id: \.self) { language in
                    AtlasMenuRow(icon: "chevron.left.forwardslash.chevron.right", title: language) {
                        choose(.init(title: "Port to \(language)", instruction: "Translate this program into idiomatic \(language). Preserve all behavior and comments.",
                                     targetLanguage: language))
                    }
                }
            }
            Divider().padding(.vertical, 4)
            let scope = hasSelection && page != .language ? "selection and nearby text" : "document"
            Text("Sends the \(scope) to \(provider). Review changes before applying them.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 11).padding(.vertical, 5)
        }
        .frame(width: 244).padding(6)
    }

    private var writing: some View {
        Group {
            row("text.bubble", "Suggest edits", "Give targeted, actionable edits that improve clarity, structure and impact. Explain each suggestion briefly.", review: true)
            subpage(.length, icon: "arrow.up.and.down.text.horizontal")
            subpage(.level, icon: "book")
            row("paintbrush", "Add final polish", "Check grammar, consistency, flow and clarity, while preserving the writer’s voice and all factual details.")
            row("face.smiling", "Add emojis", "Add a few relevant emojis for emphasis. Leave the rest of the text intact.")
        }
    }

    private var coding: some View {
        Group {
            row("checkmark.bubble", "Review code", "Review the code for correctness, edge cases, clarity and performance. Explain the specific effect of each proposed change.", review: true)
            row("text.append", "Add logs", "Add useful diagnostic logging for control flow and failures. Avoid logging private data, credentials or request contents.")
            row("text.bubble", "Add comments", "Add concise comments explaining intent and non-obvious decisions. Do not change behavior.")
            row("ladybug", "Fix bugs", "Fix bugs while preserving public interfaces, comments and intended behavior. Avoid unrelated changes.")
            subpage(.language, icon: "arrow.left.arrow.right")
        }
    }

    private func subpage(_ target: Page, icon: String) -> some View {
        AtlasMenuRow(icon: icon, title: target.rawValue, disclosure: "chevron.right") { page = target }
    }

    private func row(_ icon: String, _ title: String, _ instruction: String, review: Bool = false) -> some View {
        AtlasMenuRow(icon: icon, title: title) {
            choose(.init(title: title, instruction: instruction, review: review))
        }
    }
}
