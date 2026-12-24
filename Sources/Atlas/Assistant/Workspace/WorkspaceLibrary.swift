import Foundation
import Observation

enum WorkspaceSection: String, Identifiable, CaseIterable {
    case research = "Research", compare = "Compare", notebook = "Notebook", prompts = "Prompts", chats = "Chats"
    var id: Self { self }
    // Preserve the routing and accessibility identifiers. On Mac, Notebook
    // is the separate rich-text tool in the Workspace launcher.
    var title: String { self == .notebook ? WorkspaceAnswers.title : rawValue }
    var icon: String {
        switch self {
        case .research: "globe.americas"
        case .compare: "rectangle.split.2x1"
        case .notebook: "book.closed"
        case .prompts: "text.bubble"
        case .chats: "bubble.left.and.bubble.right"
        }
    }
}

enum WorkspaceAnswers {
    #if os(macOS)
    static let title = "Saved answers"
    static let saved = "Added to Saved answers"
    static let reportSaved = "Report added to Saved answers"
    static let comparisonSaved = "Comparison added to Saved answers"
    static let empty = "No saved answers yet"
    static let updateFailed = "Couldn’t update Saved answers"
    static let reportDetails = "Reports and links stay in Saved answers. These excerpts are temporary."
    static let full = "You’ve reached the limit for Saved answers. Export or remove an older entry before saving."
    static let invalid = "TACTIX Meridian couldn’t verify your saved answers. The saved file is unchanged."
    static let locked = "Unlock this profile to open Saved answers."
    #else
    static let title = "Notebook"
    static let saved = "Saved to Notebook"
    static let reportSaved = "Report saved to Notebook"
    static let comparisonSaved = "Comparison saved to Notebook"
    static let empty = "Your notebook is empty"
    static let updateFailed = "Couldn’t update the notebook"
    static let reportDetails = "Notebook saves the report and links. These excerpts are temporary."
    static let full = "The notebook is full. Export or remove an older entry before saving."
    static let invalid = "TACTIX Meridian couldn’t verify this notebook. The saved file is unchanged."
    static let locked = "Unlock this profile before opening its notebook."
    #endif
}

struct WorkspaceRoute: Identifiable {
    let id = UUID()
    var section: WorkspaceSection = .research
    var draft: WorkspaceDocument?

    static func save(_ message: AssistantMessage, question: String?) -> Self {
        let title = WorkspaceDocument.heading(question ?? message.content, fallback: "Saved answer")
        return Self(section: .notebook, draft: WorkspaceDocument(title: title, body: message.content,
            sources: message.research?.sources ?? []))
    }
}

struct WorkspaceDocument: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case note, report, comparison, prompt

        var label: String {
            switch self {
            case .note: "Note"
            case .report: "Report"
            case .comparison: "Comparison"
            case .prompt: "Prompt"
            }
        }

        var icon: String {
            switch self {
            case .note: "note.text"
            case .report: "doc.text.magnifyingglass"
            case .comparison: "rectangle.split.2x1"
            case .prompt: "text.bubble"
            }
        }
    }

    var id = UUID()
    var kind: Kind = .note
    var title = ""
    var body = ""
    var tags = ""
    var pinned = false
    var sources: [ResearchSource] = []
    var revision: UUID?
    var updatedAt = Date()

    var tagList: [String] {
        tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func heading(_ value: String, fallback: String) -> String {
        let first = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "#*")))
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(100))
    }

    func matches(_ query: String) -> Bool {
        WorkspaceSearch.matches(query, in: [title, body, tags, kind.label] + sources.flatMap { [$0.title, $0.publicURL?.host ?? ""] })
    }

    var markdown: String {
        var content = "# " + title + "\n\n" + body
        let links = sources.enumerated().compactMap { i, source -> String? in
            guard let url = source.publicURL else { return nil }
            let label = source.title.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            return "\(i + 1). [\(label)](<\(url.absoluteString)>)"
        }
        if !links.isEmpty { content += "\n\n## Sources\n\n" + links.joined(separator: "\n") }
        if !tagList.isEmpty { content += "\n\nTags · " + tagList.joined(separator: ", ") }
        return content + "\n"
    }

    var exportName: String {
        let name = title.components(separatedBy: .controlCharacters.union(.init(charactersIn: "/\\:*?\"<>|.")))
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (name.isEmpty ? "TACTIX Meridian" : AppleTextBudget.prefix(name, bytes: 96)) + ".md"
    }

    func duplicate() -> Self {
        var copy = self
        copy.id = UUID()
        copy.revision = nil
        copy.pinned = false
        copy.title = String(title.prefix(144)) + " (copy)"
        return copy
    }
}

enum WorkspaceSearch {
    static func matches(_ query: String, in fields: [String]) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            fields.contains { $0.localizedStandardContains(String(term)) }
        }
    }

    static func chats(_ chats: [AssistantConversation], matching query: String) -> [AssistantConversation] {
        chats.filter { conversation in
            matches(query, in: [conversation.title] + conversation.messages.filter { $0.role != .tool }.map(\.content))
        }
    }
}

enum WorkspaceLibraryError: LocalizedError {
    case empty, tooLong, full, conflict, invalid, locked
    var errorDescription: String? {
        switch self {
        case .empty: "Add some text before saving."
        case .tooLong: "Use up to 160 characters for the title, 240 for tags and 128 KB for the text."
        case .full: WorkspaceAnswers.full
        case .conflict: "This entry changed in another window. Save a copy to keep your edits."
        case .invalid: WorkspaceAnswers.invalid
        case .locked: WorkspaceAnswers.locked
        }
    }
}

/// Each window reads the latest encrypted record before committing an edit.
/// The version belongs to one document, so editing another entry never
/// invalidates pending changes and deleting a document cannot resurrect it.
@MainActor @Observable
final class WorkspaceLibrary {
    static let key = "assistant-workspace-v1"
    @ObservationIgnored private let vault: EncryptedVault
    private(set) var items: [WorkspaceDocument] = []
    private(set) var loadError: String?

    init(vault: EncryptedVault) {
        self.vault = vault
        reload()
    }

    func reload() {
        do {
            items = try read()
            loadError = nil
        } catch {
            items = []
            loadError = error.localizedDescription
        }
    }

    func list(prompts: Bool, matching query: String) -> [WorkspaceDocument] {
        items.filter { ($0.kind == .prompt) == prompts && $0.matches(query) }
            .sorted { $0.pinned == $1.pinned ? $0.updatedAt > $1.updatedAt : $0.pinned }
    }

    private func read() throws -> [WorkspaceDocument] {
        guard vault.state == .ready else { throw WorkspaceLibraryError.locked }
        let latest = try vault.read([WorkspaceDocument].self, key: Self.key) ?? []
        guard Set(latest.map(\.id)).count == latest.count,
              latest.allSatisfy({ $0.revision != nil }) else { throw WorkspaceLibraryError.invalid }
        return latest
    }

    @discardableResult
    func save(_ draft: WorkspaceDocument) throws -> WorkspaceDocument {
        var document = draft
        guard !document.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkspaceLibraryError.empty }
        document.title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if document.title.isEmpty {
            document.title = WorkspaceDocument.heading(document.body, fallback: document.kind.label)
        }
        guard document.title.count <= 160, document.tags.count <= 240, document.body.utf8.count <= 131_072,
              document.sources.count <= 5 else { throw WorkspaceLibraryError.tooLong }
        var latest = try read()
        let existing = latest.first { $0.id == document.id }
        guard existing?.revision == document.revision else { throw WorkspaceLibraryError.conflict }
        latest.removeAll { $0.id == document.id }
        document.revision = UUID()
        document.updatedAt = Date()
        latest.insert(document, at: 0)
        guard latest.count <= 500, try JSONEncoder().encode(latest).count <= 8 * 1_024 * 1_024 else { throw WorkspaceLibraryError.full }
        try persist(latest)
        return document
    }

    func delete(_ document: WorkspaceDocument) throws {
        var latest = try read()
        guard let index = latest.firstIndex(where: { $0.id == document.id }),
              latest[index].revision == document.revision else { throw WorkspaceLibraryError.conflict }
        latest.remove(at: index)
        try persist(latest)
    }

    private func persist(_ updated: [WorkspaceDocument]) throws {
        try vault.write(updated, key: Self.key)
        items = updated
        loadError = nil
    }
}

struct WorkspaceTemplate: Identifiable {
    var id: String { title }
    var title: String
    var symbol: String
    var text: String
    static let starters = [
        Self(title: "Explain simply", symbol: "lightbulb", text: "Explain this in everyday language. Give one concrete example and define any technical terms.\n\n"),
        Self(title: "Compare options", symbol: "rectangle.split.2x1", text: "Compare these options in a short table. Cover the trade-offs, costs and constraints. End with a recommendation for my situation.\n\n"),
        Self(title: "Check a claim", symbol: "checkmark.seal", text: "Separate the evidence for this claim from its assumptions. Point out missing information and tell me what to verify next.\n\n"),
        Self(title: "Review code", symbol: "chevron.left.forwardslash.chevron.right", text: "Review the following code for correctness and performance. Prioritize concrete problems, suggest minimal fixes and provide a test for each fix.\n\n"),
        Self(title: "Polish writing", symbol: "pencil.line", text: "Fix the spelling, grammar and flow. Keep my tone and meaning. Return just the revised text.\n\n"),
        Self(title: "Make a checklist", symbol: "checklist", text: "Turn the material below into a prioritized Markdown checklist. Include dependencies and flag any missing decisions.\n\n")
    ]
}
