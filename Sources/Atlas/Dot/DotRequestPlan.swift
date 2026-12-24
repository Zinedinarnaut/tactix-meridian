import Foundation
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// No text or provider credentials cross the planning ABI. Keep the host's
/// Unicode matching and attachment, credential and visibility checks in Swift.
struct DotRequestPlan {
    enum Route: UInt8 {
        case invalid = 0, chat, voice, research, page, skill, scheduled, calculator
        var allowsContext: Bool {
            #if ATLAS_RUST_DOT
            return atlas_dot_allows_context(rawValue)
            #else
            return self == .chat || self == .voice
            #endif
        }
    }

    let route: Route
    let effort: ReasoningEffort
    let fastConversation: Bool
    private let cloud: Bool

    // The store needs this decision before copying any memories or history.
    static func allowsContext(options: ResearchOptions, scheduled: Bool, attached: Bool, hasSkill: Bool) -> Bool {
        classify(options, scheduled: scheduled, attached: attached, skill: hasSkill, voice: false).allowsContext
    }

    private static func classify(_ options: ResearchOptions, scheduled: Bool, attached: Bool,
                                 skill: Bool, voice: Bool) -> Route {
        #if ATLAS_RUST_DOT
        let raw = atlas_dot_route(options.tool.searches, options.tool == .calculator, options.swarm,
                                  scheduled, attached, skill, voice)
        return Route(rawValue: raw) ?? .invalid
        #else
        if options.tool == .calculator && options.swarm { return .invalid }
        if attached && (scheduled || options.active) { return .invalid }
        if skill && (scheduled || attached || options.active) { return .invalid }
        if options.tool == .calculator { return .calculator }
        if options.active { return .research }
        if scheduled { return .scheduled }
        if attached { return .page }
        if skill { return .skill }
        return voice ? .voice : .chat
        #endif
    }

    init(_ input: DotRequest, question: String, setting: ReasoningEffort) {
        let route = Self.classify(input.options, scheduled: input.scheduled, attached: input.attachment != nil || input.imageJPEG != nil,
                                  skill: input.skill != nil, voice: input.voice)
        self.init(route: route, scheduled: input.scheduled, cloud: input.provider == .groq,
                  mode: input.responseMode, question: question, setting: setting)
    }

    fileprivate init(route: Route, scheduled: Bool, cloud: Bool, mode: DotResponseMode,
                     question: String, setting: ReasoningEffort) {
        self.route = route
        self.cloud = cloud
        let bytes = question.utf8.count
        let complex = route == .chat && mode == .adaptive && setting != .high && bytes <= 800
            && question.range(of: #"(?i)\b(debug|prove|trade.?offs|architecture|reason through|step by step|analyse|analyze|compare)\b"#,
                              options: .regularExpression) != nil
        #if ATLAS_RUST_DOT
        let modeID: UInt8 = switch mode { case .adaptive: 0; case .fast: 1; case .deep: 2 }
        let settingID: UInt8 = switch setting { case .low: 0; case .medium: 1; case .high: 2 }
        let reply = atlas_dot_reply_plan(route.rawValue, scheduled, cloud, modeID, settingID, bytes, complex)
        effort = switch reply.effort { case 2: .high; case 1: .medium; default: .low }
        fastConversation = reply.fast_conversation
        #else
        fastConversation = cloud && route.allowsContext && (route == .voice || mode == .fast)
        if scheduled || route == .invalid || route == .calculator { effort = .low }
        else if !route.allowsContext { effort = setting }
        else if route == .voice || mode == .fast { effort = .low }
        else if mode == .deep || setting == .high || bytes > 800 || complex { effort = .high }
        else { effort = .medium }
        #endif
    }

    func promptLimit(extendedLocal: Bool) -> Int {
        #if ATLAS_RUST_DOT
        return atlas_dot_prompt_limit(cloud, extendedLocal, effort.responseTokens, GroqAssistantClient.maxPromptBytes)
        #else
        if cloud { return min(GroqAssistantClient.maxPromptBytes, max(0, 6_950 - effort.responseTokens)) }
        return extendedLocal ? 6_000 : 1_700
        #endif
    }

    func history(from messages: [AssistantMessage]) -> [AssistantMessage] {
        guard route.allowsContext else { return [] }
        let pair = messages.suffix(2)
        guard pair.first?.role == .user, pair.last?.role == .assistant,
              pair.allSatisfy({ !$0.isStreaming && $0.contextTitle == nil && !AtlasSearchQuery.looksSensitive($0.content) })
        else { return [] }
        return Array(pair)
    }
}

extension DotResponseMode {
    func effort(for prompt: String, setting: ReasoningEffort, voice: Bool) -> ReasoningEffort {
        DotRequestPlan(route: voice ? .voice : .chat, scheduled: false, cloud: false,
                       mode: self, question: prompt, setting: setting).effort
    }
}
