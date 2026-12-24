import Foundation

/// Only the user's current request and their scheduling clarifications go to the planner.
/// Neither a page, prior research nor a skill can submit a task or supply approval.
enum DotPlanner {
    struct Proposal: Equatable {
        var title: String
        var date: Date
        var cadence: DotCadence
        var reminder: Bool
        var options: ResearchOptions
        var pi: Bool
        var summary: Bool

        var supportsPi: Bool { reminder || [.github, .wikipedia].contains(options.tool) }
        var cloudPlan: DotCloudPlan {
            .init(kind: reminder ? .reminder : options.tool == .github ? .github : .wikipedia,
                  prompt: title, keywords: options.keywords, cadence: cadence, nextRun: date,
                  summarize: !reminder && summary ? true : nil)
        }
        var when: String {
            let local = date.formatted(date: .abbreviated, time: .shortened)
            return "\(cadence.title) · \(local) \(TimeZone.current.abbreviation(for: date) ?? "")"
        }
    }

    enum Plan {
        case clarify(String)
        case ready(Proposal)
    }

    private struct Fields: Decodable {
        let title: String
        let time: String
        let repeatEvery: DotCadence
        let kind: String
        let keywords: String
    }

    static func isRequest(_ message: String) -> Bool {
        let t = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if t.firstMatch(of: #/^(?:how|why|what|when|where|explain|write (?:a |an )?(?:story|poem)|don.t|do not|cancel|stop|delete)\b/#) != nil { return false }
        return t.firstMatch(of: #/\b(?:remind me|reminder|schedule (?:a |an |me |this |for )?|set (?:a |an )?(?:task|timer|alarm)|ping me|notify me|alert me|wake me|watch (?:github|this github)|every (?:day|week|hour|morning|evening|night|monday|tuesday|wednesday|thursday|friday|saturday|sunday)|(?:daily|weekly|hourly) (?:at|report|summary|update|check))\b/#) != nil
            || t.firstMatch(of: #/^(?:(?:can|could|would) you |please )?(?:check|watch|monitor|send|research|summarize|search|give me|run|look up)\b.+\b(?:at \d|daily|weekly|hourly|tomorrow|each (day|morning|week))\b/#) != nil
    }

    static func instructions(_ input: String, now: Date) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        return """
        Extract one draft schedule from my messages. Last correction wins. Current local time \(clock.string(from: now)), \(TimeZone.current.identifier). Output ONLY a JSON object:
        {"title":"task or reminder without timing","time":"yyyy-MM-dd HH:mm","repeatEvery":"once","kind":"reminder","keywords":""}
        time = next future local date and time, or "" if unspecified. Morning 08:00, evening 18:00. Only once, hourly, daily or weekly. Use "" for time if the cadence cannot be represented. Use kind reminder for reminders and timers, github or wikipedia for those lookups, web for public searches, task for an offline writing or analysis request. For searches return only public search terms or owner/repo in keywords. Missing title or keywords = "". Never add facts. Do not execute anything.
        Messages
        \(input)
        """
    }

    static func parse(_ answer: String?, input: String, now: Date, calendar: Calendar = .current,
                      connected: Bool, canSummarize: Bool) -> Plan {
        let lowered = input.lowercased()
        if lowered.firstMatch(of: #/\b(?:weekdays|weekends|monthly|yearly|every (?:weekday|weekend|month|year|\d+ (?:hours?|minutes?|days?|weeks?)))\b/#) != nil {
            return .clarify("I can schedule once, hourly, daily or weekly. Could you give me a new request with one of those intervals?")
        }
        var info: Fields?
        if let answer, let json = try? object(answer) {
            info = try? JSONDecoder().decode(Fields.self, from: Data(json.utf8))
        }
        let isReminder = lowered.firstMatch(of: #/\b(remind me|reminder|ping me|notify me|timer|alert me|wake me|alarm)\b/#) != nil
        let exactOffset = lowered.firstMatch(of: #/\bin ([0-9]{1,4}) (min(?:ute)?|hr|hour|day)s?\b/#)
        let hint = DotScheduleSuggestion(input, now: now, calendar: calendar)
        var when: Date?
        if let info, !info.time.isEmpty {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.calendar = calendar
            fmt.timeZone = calendar.timeZone
            fmt.dateFormat = "yyyy-MM-dd HH:mm"
            fmt.isLenient = false
            if let value = fmt.date(from: info.time), fmt.string(from: value) == info.time { when = value }
        }
        // Anchor short offsets at submit time, not the instant the model completed.
        if let offset = exactOffset, let count = Int(offset.1), !input.contains("\n") {
            when = calendar.date(byAdding: offset.2 == "day" ? .day : offset.2.hasPrefix("min") ? .minute : .hour, value: count, to: now)
        } else if when == nil && info == nil && lowered.firstMatch(of: #/\b(?:today|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next|tonight|on \d)\b/#) == nil,
                  lowered.firstMatch(of: #/\b(?:at\s+(?:[01]?\d|2[0-3])(?::[0-5]\d)?\s*(?:am|pm)?|every (?:hour|morning|evening)|hourly)\b/#) != nil {
            when = hint.date
        }
        guard let when, when > now, when.timeIntervalSince(now) < 366 * 86_400 else {
            return .clarify("When should I do that? Try “tomorrow at 8 am” or “every Monday at 5 pm”.")
        }
        var title = info?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty && isReminder {
            title = input.replacingOccurrences(of: #"(?i)^.*?\b(?:remind me|reminder|ping me|notify me)\s*(?:to\s+)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\b(?:in \d+ (?:minute|min|hour|hr|day)s?|tomorrow|at \d{1,2}(?::\d\d)?\s*(?:am|pm)?|every (?:day|hour|morning|evening))\b"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"(?i)^to\s+"#, with: "", options: .regularExpression)
        }
        guard !title.isEmpty, title.utf8.count <= 1000, !AtlasSearchQuery.looksSensitive(title) else {
            return .clarify("What would you like me to do at that time?")
        }
        let reminder = isReminder || info?.kind == "reminder"
        let tool = reminder ? AtlasResearchTool.none : AtlasResearchTool(rawValue: info?.kind ?? "") ?? .none
        if !reminder && tool == .none && info?.kind != "task" {
            return .clarify("What should I check? Include the public keywords and a time, or start with “remind me”.")
        }
        var terms = ""
        if tool.searches {
            guard let query = try? AtlasSearchQuery.validate(info?.keywords ?? "") else {
                return .clarify("Which public keywords or GitHub repository should I check?")
            }
            terms = query
        }
        let options = ResearchOptions(tool: tool, keywords: terms)
        let wantsMac = lowered.contains("on my mac") || lowered.contains("on this mac") || lowered.contains("locally")
        let asksPi = lowered.firstMatch(of: #/\b(?:on (?:my |the )?(?:raspberry )?pi|(?:on|in) (?:the )?(?:dot )?cloud)\b/#) != nil
        let supportsPi = reminder || tool == .github || tool == .wikipedia
        if asksPi && (!connected || !supportsPi) {
            return .clarify(connected ? "Dot Cloud handles reminders, GitHub and Wikipedia. Would you like to run this on your Mac instead?" : "Connect to Dot Cloud in my profile first, or ask to run this on your Mac.")
        }
        return .ready(.init(title: title, date: when, cadence: info?.repeatEvery ?? hint.cadence,
                            reminder: reminder, options: options, pi: supportsPi && connected && !wantsMac,
                            summary: canSummarize && !reminder && lowered.contains("summar")))
    }

    static func object(_ raw: String) throws -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{60}\u{60}\u{60}"), text.hasSuffix("\u{60}\u{60}\u{60}"), let line = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: line)...].dropLast(3))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw DotMCPError.arguments }
        return String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]), as: UTF8.self)
    }

    @MainActor static func generate(_ prompt: String, assistant: AssistantStore) async throws -> String {
        let provider = assistant.configuration.provider
        let key = assistant.groqCredentialID
        guard prompt.utf8.count <= 5_000, provider != .apple || prompt.count <= 2_000 else {
            throw AssistantError.api("Shorten the request or supply a JSON object directly for this tool.")
        }
        let model = try assistant.dotClients(provider: provider, keyID: key).model
        let request = AppleAssistantRequest(prompt: prompt, history: [], context: nil, memories: [], agent: false, validate: {
            try assistant.validateWorkspace(provider: provider, keyID: key)
        }, effort: .low)
        var result = ""
        try await model.respond(request: request, toolHandler: nil, onSnapshot: { result = $0 }, onContextNote: { _ in })
        try assistant.validateWorkspace(provider: provider, keyID: key)
        return result
    }
}
