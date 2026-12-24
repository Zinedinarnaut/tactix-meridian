import Foundation

enum DotCloudKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case reminder, github, wikipedia
    var id: Self { self }
    var title: String {
        switch self {
        case .reminder: "Reminder"
        case .github: "GitHub"
        case .wikipedia: "Wikipedia"
        }
    }
    var icon: String {
        switch self {
        case .reminder: "bell"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .wikipedia: "book"
        }
    }
}

/// Deliberately distinct from DotRequest. There is no chat, attachment, memory,
/// browser credential, model configuration or API key on the wire.
struct DotCloudPlan: Encodable, Sendable {
    var id = UUID()
    var kind: DotCloudKind = .reminder
    var prompt = ""
    var keywords = ""
    var cadence: DotCadence = .once
    var nextRun = Date().addingTimeInterval(10 * 60)
    var summarize: Bool? = nil

    func validationError(at now: Date = Date()) -> String? {
        let title = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 1_000 else { return "Enter a short title, up to 1,000 bytes." }
        guard !AtlasSearchQuery.looksSensitive(title),
              title.range(of: #"(?i)ctos_[ar]_[\w-]{12,}"#, options: .regularExpression) == nil else {
            return "Remove private credentials from the title."
        }
        guard (-300...366 * 86_400).contains(nextRun.timeIntervalSince(now)) else {
            return "Choose a time within the next year."
        }
        if kind != .reminder {
            guard keywords.utf8.count <= 200, let publicTerms = try? AtlasSearchQuery.validate(keywords),
                  publicTerms.range(of: #"(?i)[@?=#\p{Cc}]|gsk_|sk-|ghp_|github_pat_|ctos_|bearer |://|private key"#,
                                    options: .regularExpression) == nil else {
                return "Use public keywords without links or email, up to 200 bytes."
            }
        }
        return nil
    }
}

struct DotCloudJob: Decodable, Sendable, Identifiable {
    let id: UUID
    let kind: DotCloudKind
    let prompt: String
    let keywords: String
    let cadence: DotCadence
    let nextRun: Date
    let paused: Bool
    let lastRun: Date?
    let lastError: String?
    let summarize: Bool?

    var completed: Bool { cadence == .once && paused && lastRun != nil }
}

struct DotCloudOutput: Decodable, Sendable, Identifiable {
    let id: UUID
    let jobID: UUID
    let prompt: String
    let text: String
    let createdAt: Date
    let sources: [ResearchSource]
}

struct DotCloudState: Decodable, Sendable {
    var jobs: [DotCloudJob] = []
    var outputs: [DotCloudOutput] = []
    var canSummarize: Bool?

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard data.count <= 1_048_576, let state = try? decoder.decode(Self.self, from: data),
              state.jobs.count <= 24, state.outputs.count <= 48,
              Set(state.jobs.map(\.id)).count == state.jobs.count,
              Set(state.outputs.map(\.id)).count == state.outputs.count,
              state.jobs.allSatisfy({ $0.prompt.utf8.count <= 1_000 && $0.keywords.utf8.count <= 200 }),
              state.outputs.allSatisfy({ $0.prompt.utf8.count <= 1_000 && $0.text.utf8.count <= 1_800 && $0.sources.count <= 5 })
        else { throw CTOSAccountError.invalidResponse }
        return state
    }
}

/// All paths are relative to the configured account origin. The same job or
/// run identifier survives a 401 and session rotation.
enum DotCloudCommand: Sendable {
    case state, create(DotCloudPlan), pause(UUID, Bool), run(UUID, requestID: UUID), remove(UUID)

    var path: String {
        let root = "v1/browser/dot/"
        switch self {
        case .state: return root + "state"
        case .create: return root + "jobs"
        case let .pause(id, _): return root + "jobs/\(id.uuidString.lowercased())/pause"
        case let .run(id, _): return root + "jobs/\(id.uuidString.lowercased())/run"
        case let .remove(id): return root + "jobs/\(id.uuidString.lowercased())"
        }
    }

    var method: String {
        switch self {
        case .state: "GET"
        case .remove: "DELETE"
        default: "POST"
        }
    }

    func payload() throws -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64(date.timeIntervalSince1970))
        }
        switch self {
        case .state, .remove: return nil
        case var .create(plan):
            guard plan.validationError() == nil else { throw CTOSAccountError.http(400) }
            plan.prompt = plan.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            plan.keywords = plan.kind == .reminder ? "" : plan.keywords.trimmingCharacters(in: .whitespacesAndNewlines)
            if plan.kind == .reminder || plan.summarize != true { plan.summarize = nil }
            return try encoder.encode(plan)
        case let .pause(_, paused): return try encoder.encode(["paused": paused])
        case let .run(_, requestID): return try encoder.encode(["requestID": requestID])
        }
    }
}
