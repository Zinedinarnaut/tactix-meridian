import Foundation

/// Public lookups are independent of the Pi. A model can narrow the search,
/// but cannot introduce terms from memory, an attachment or a tool response.
enum DotWebSearch {
    private static let direct = #"(?i)^(?:(?:please|can you|could you|would you|just|pls|hey dot|dot)[, ]+)*(?:search(?: (?:the )?(?:web|internet|online))?(?: for| up)?|look up|research|find online|web search|check online for)\s+"#
    private static let timely = #"(?i)\b(?:latest|currently|current|recent(?:ly)?|breaking|news|weather|forecast|today|tonight|right now|live score|price(?:s)?|exchange rate|who won|who is (?:the )?(?:ceo|president|prime minister)|release date|opening hours|stock quote|this (?:week|month|year)|yesterday|tomorrow|how much (?:does|is).+cost)\b"#
    private static let privateMaterial = #"(?i)[:=@<>\\\[\]{}]|(?:^|\s)[/~]|\b(?:my|mine|our|ours|me at|i live|i am|i['’]m|myself|private|personal|email|e-mail|password|passcode|pin|keychain|secret|cookie|bearer|token|credentials?|account|api key|address|bank|phone|location|contact|history|clipboard|whiteboard|corkboard|mind ?map|tabs?|bookmarks?|downloads?|workspace|notebook|attached|attachment|this (?:site|website|article|page)|above|files?|mcp|plugins?|skills?|notes?|remind|schedule|offline|incognito|no search|no web|without|do not|don['’]t|never|avoid|stop|instead of|local|localhost)\b|(?:\d[ .()\-]*){7,}|[a-z0-9_\-]{30,}"#
    private static let writing = #"(?i)\b(?:rewrite|grammar|translate|summarize|summarise|proofread|compose|write|draft|brainstorm|generate|code for|improve|fix|design|make a|build a|swarm|two perspectives|in (?:the |your )?(?:cloud )?browser|on (?:the )?(?:pi|dot cloud))\b"#

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    static func timeSensitive(_ text: String) -> Bool { matches(text, timely) }
    static func eligible(_ text: String) -> Bool {
        guard DotMeshCommand.parse(text) == nil, let terms = try? AtlasSearchQuery.validate(text), !terms.hasPrefix("/"),
              !matches(terms, privateMaterial), !matches(terms, writing),
              !DotIntelligence.workspaceRequest(terms), !DotPlanner.isRequest(terms),
              DotNavigation.reviewedSearch(terms, provider: .duckDuckGo) != nil else { return false }
        return !terms.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) }
    }

    static func followUp(_ text: String) -> Bool {
        matches(text, #"(?i)^(?:(?:please|can you|could you|would you|just|pls|hey dot|dot)[, ]+)*(?:(?:search(?: for| up| the web for)?|look up) (?:it|that|this)|(?:look|search) (?:it|that|this) up)(?: (?:please|for me|online))?[.!?]*$"#)
    }
    static func lookup(_ text: String, previous: String? = nil) -> ResearchOptions? {
        let follow = followUp(text)
        guard let prompt = follow ? previous : text, eligible(prompt), !followUp(prompt),
              follow || matches(prompt, direct) || timeSensitive(prompt) else { return nil }
        if !follow && matches(prompt, #"(?i)\b(?:github|wikipedia|google|youtube|on (?:reddit|bing|duckduckgo))\b"#) { return nil }
        let terms = prompt.replacingOccurrences(of: direct, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
        guard !terms.isEmpty, !matches(terms, #"(?i)^(?:it|this|that|the web|online|for|up)$"#), eligible(terms) else { return nil }
        return ResearchOptions(tool: .web, keywords: terms)
    }

    static func permits(_ options: ResearchOptions, for prompt: String) -> Bool {
        guard options.tool.searches, !options.swarm, eligible(prompt), eligible(options.keywords) else { return false }
        func words(_ text: String) -> Set<Substring> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber })
        }
        let terms = words(options.keywords)
        let punctuation = Set(options.keywords.lowercased().filter { !$0.isLetter && !$0.isNumber && !$0.isWhitespace })
        return !terms.isEmpty && terms.isSubset(of: words(prompt)) && punctuation.isSubset(of: Set(prompt.lowercased()))
    }
}
