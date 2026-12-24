import Foundation

/// Transient input to a single run. Page text never enters a plan or chat record.
struct DotRequest: Sendable {
    var prompt: String
    var name: String
    var provider: AssistantProvider
    var options = ResearchOptions()
    var memories: [String] = []
    var rankedMemories: [String]? = nil
    var history: [AssistantMessage] = []
    var scheduled = false
    var attachment: PageContext?
    var skill: DotSkill?
    var skillRun: DotSkillRun?
    var voice = false
    var responseMode: DotResponseMode = .adaptive
    var automaticEffort: ReasoningEffort?
    var imageJPEG: Data? = nil
}

enum DotEvent: Sendable {
    case progress(String)
    case snapshot(String)
}

struct DotReply: Sendable {
    var text: String
    var research: ResearchReceipt?
    var reaction: DotSignal.Kind?
}

enum DotCadence: String, CaseIterable, Codable, Identifiable, Sendable {
    case once, hourly, daily, weekly
    var id: Self { self }
    var title: String { rawValue.capitalized }

    /// Skip missed intervals in one step. Use local wall time across DST changes.
    func next(after now: Date, anchor: Date, calendar: Calendar = .current) -> Date? {
        guard self != .once else { return nil }
        var parts: Set<Calendar.Component> = [.minute, .second]
        if self != .hourly { parts.insert(.hour) }
        if self == .weekly { parts.insert(.weekday) }
        return calendar.nextDate(after: now, matching: calendar.dateComponents(parts, from: anchor),
                                 matchingPolicy: .nextTimePreservingSmallerComponents)
    }
}

struct DotMemory: Identifiable, Codable, Sendable {
    var id = UUID()
    let text: String
    let provider: AssistantProvider
    let credentialID: UUID?
    // Missing on notes created before automatic learning was introduced.
    var learned: Bool? = nil
    var isAutomatic: Bool { learned == true }
}

struct DotJob: Identifiable, Codable, Sendable {
    var id = UUID()
    let prompt: String
    let provider: AssistantProvider
    let credentialID: UUID?
    let reminder: Bool
    let cadence: DotCadence
    let anchor: Date
    var nextRun: Date
    var paused = false
    var lastRun: Date?
    var lastError: String?

    // Only an explicitly scheduled task may retain search consent. A saved
    // conversation or a follow-up never enables a network tool on its own.
    private let tool: AtlasResearchTool
    private let keywords: String
    private let swarm: Bool
    var options: ResearchOptions { .init(tool: tool, keywords: keywords, swarm: swarm) }

    init(prompt: String, provider: AssistantProvider, credentialID: UUID?, at: Date,
         cadence: DotCadence, options: ResearchOptions, reminder: Bool) {
        self.prompt = prompt
        self.provider = provider
        self.credentialID = credentialID
        self.reminder = reminder
        self.cadence = cadence
        anchor = at
        nextRun = at
        tool = options.tool
        keywords = options.tool.searches ? options.keywords.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        swarm = options.swarm
    }
}
