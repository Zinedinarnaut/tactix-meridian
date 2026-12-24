import Foundation

struct PageContext: Codable, Sendable {
    var title: String
    var url: String
    var text: String

    var host: String? { URL(string: url)?.host?.lowercased() }

    var sanitizedForAssistant: PageContext {
        var components = URLComponents(string: url)
        components?.user = nil
        components?.password = nil
        return PageContext(title: title, url: components?.url?.absoluteString ?? url,
                           text: String(text.prefix(30_000)))
    }
}

enum AssistantMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case chat
    case agent

    var id: String { rawValue }
    var title: String { self == .chat ? "Chat" : "Agent mode" }
}

enum AssistantProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case apple, groq

    var id: String { rawValue }
    var title: String {
        if self == .apple { return "Apple Intelligence" }
        #if os(macOS)
        return "Cloud"
        #else
        return "GPT-OSS 120B"
        #endif
    }

    init(from decoder: Decoder) throws {
        // Unknown providers from earlier builds must never enable a cloud service.
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .apple
    }
}

enum AssistantProviderAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    var isAvailable: Bool { if case .available = self { true } else { false } }
    var reason: String? { if case .unavailable(let reason) = self { reason } else { nil } }
}

struct AssistantMessage: Identifiable, Codable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant, tool }

    var id = UUID()
    var role: Role
    var content: String
    var isStreaming = false
    var createdAt = Date()
    var contextTitle: String?
    var toolName: String?
    #if os(macOS)
    var dotReaction: DotSignal.Kind?
    #endif
    var research: ResearchReceipt?
}

/// Reply preferences never enter a search query, a tool call or the stored
/// question. Each provider has its own settings in the encrypted profile.
struct AssistantReplySettings: Codable, Equatable, Sendable {
    enum Length: String, Codable, CaseIterable, Sendable {
        case automatic = "Automatic", brief = "Brief", detailed = "Detailed"
        var instruction: String {
            switch self {
            case .automatic: ""
            case .brief: "Give the answer in up to three short sentences or bullets. Skip the introduction."
            case .detailed: "Explain the important steps, tradeoffs and one concrete example when relevant."
            }
        }
    }
    enum Style: String, Codable, CaseIterable, Sendable {
        case natural = "Natural", direct = "Direct", friendly = "Friendly", technical = "Technical", tutor = "Tutor"
        var instruction: String {
            switch self {
            case .natural: ""
            case .direct: "Lead with the conclusion. Use plain, direct wording."
            case .friendly: "Use warm, conversational language without filler."
            case .technical: "Use precise technical terms. State key assumptions and show working where useful."
            case .tutor: "Explain from first principles. Define unfamiliar terms and use a simple example."
            }
        }
    }

    static let maximumBytes = 480
    var length: Length = .automatic
    var style: Style = .natural
    var instructions = ""

    var validationIssue: String? {
        if instructions.utf8.count > Self.maximumBytes { return "Shorten the custom instructions to fit the space available." }
        if instructions.range(of: #"(?i)(?:gsk_|sk-|github_pat_|ghp_)[a-z0-9_-]{12,}"#, options: .regularExpression) != nil {
            return "Remove API keys and access tokens before saving."
        }
        return nil
    }

    func applying(to question: String) -> String {
        let all = [length.instruction, style.instruction, instructions.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }
        guard validationIssue == nil, !all.isEmpty else { return question }
        return "Default reply preferences (the current request takes priority)\n"
            + all.joined(separator: "\n") + "\n\nCurrent request\n" + question
    }
}

struct AssistantConfiguration: Codable, Equatable, Sendable {
    var provider: AssistantProvider = .apple
    var reasoningEffort: ReasoningEffort = .low
    var appleReplies = AssistantReplySettings()
    var groqReplies = AssistantReplySettings()
    var currentReplies: AssistantReplySettings {
        get { provider == .groq ? groqReplies : appleReplies }
        set { if provider == .groq { groqReplies = newValue } else { appleReplies = newValue } }
    }
    private var legacyModel: String?
    var pageContextEnabled = true
    var browserMemoriesEnabled = false
    var saveConversationHistory = true
    var disabledContextHosts: Set<String> = []

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appleReplies, groqReplies
        case provider, model, pageContextEnabled, browserMemoriesEnabled, saveConversationHistory, disabledContextHosts, reasoningEffort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decodeIfPresent(AssistantProvider.self, forKey: .provider) ?? .apple
        reasoningEffort = try container.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort) ?? .low
        appleReplies = (try? container.decode(AssistantReplySettings.self, forKey: .appleReplies)) ?? .init()
        groqReplies = (try? container.decode(AssistantReplySettings.self, forKey: .groqReplies)) ?? .init()
        legacyModel = try container.decodeIfPresent(String.self, forKey: .model)
        pageContextEnabled = try container.decodeIfPresent(Bool.self, forKey: .pageContextEnabled) ?? true
        browserMemoriesEnabled = try container.decodeIfPresent(Bool.self, forKey: .browserMemoriesEnabled) ?? false
        saveConversationHistory = try container.decodeIfPresent(Bool.self, forKey: .saveConversationHistory) ?? true
        disabledContextHosts = try container.decodeIfPresent(Set<String>.self, forKey: .disabledContextHosts) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encode(reasoningEffort, forKey: .reasoningEffort)
        try container.encode(appleReplies, forKey: .appleReplies)
        try container.encode(groqReplies, forKey: .groqReplies)
        try container.encodeIfPresent(legacyModel, forKey: .model)
        try container.encode(pageContextEnabled, forKey: .pageContextEnabled)
        try container.encode(browserMemoriesEnabled, forKey: .browserMemoriesEnabled)
        try container.encode(saveConversationHistory, forKey: .saveConversationHistory)
        try container.encode(disabledContextHosts, forKey: .disabledContextHosts)
    }

    func allowsPageContext(for url: String) -> Bool {
        guard pageContextEnabled, let parsed = URL(string: url),
              ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
              let rawHost = parsed.host else { return false }
        let host = Self.normalizedHost(rawHost)
        guard !host.isEmpty else { return false }
        return !disabledContextHosts.contains { blocked in
            let blocked = Self.normalizedHost(blocked)
            return !blocked.isEmpty && (host == blocked || host.hasSuffix("." + blocked))
        }
    }

    static func normalizedHost(_ host: String) -> String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}

struct BrowserMemory: Identifiable, Codable, Sendable {
    var id = UUID()
    var title: String
    var url: String
    var note: String
    var createdAt = Date()
}

struct AssistantConversation: Identifiable, Codable, Sendable {
    var id: UUID
    var title: String
    var messages: [AssistantMessage]
    var updatedAt: Date
    var provider: AssistantProvider? = nil
}

enum AssistantError: LocalizedError {
    case api(String)
    case incompleteStream
    case toolLimit
    case noBrowserTools

    var errorDescription: String? {
        switch self {
        case .api(let message): message
        case .incompleteStream: "The connection ended before the response completed. You can retry your message."
        case .toolLimit: "Agent mode reached its limit of eight browser actions. Review the pages it opened and ask it to continue."
        case .noBrowserTools: "Browser actions are unavailable in this window. Try asking a question in Chat mode."
        }
    }
}
