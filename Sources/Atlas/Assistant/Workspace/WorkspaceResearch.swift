import Foundation

enum WorkspaceScope: String, CaseIterable, Identifiable, Sendable {
    case overview = "General", developer = "Code", broad = "All", github = "GitHub", wiki = "Wikipedia", web = "Web"

    var id: Self { self }
    var tools: [AtlasResearchTool] {
        switch self {
        case .overview: [.web, .wikipedia]
        case .developer: [.github, .web]
        case .broad: [.web, .github, .wikipedia]
        case .github: [.github]
        case .wiki: [.wikipedia]
        case .web: [.web]
        }
    }
    var services: String { tools.map(\.service).formatted(.list(type: .and)) }
    var icon: String {
        switch self {
        case .overview, .web: "globe"
        case .developer, .github: "chevron.left.forwardslash.chevron.right"
        case .broad: "square.stack.3d.up"
        case .wiki: "book"
        }
    }
}

struct WorkspaceSource: Identifiable, Sendable, Equatable {
    let tool: AtlasResearchTool
    var hit: AtlasSearchHit
    var id: URL { hit.source.url }
    var extended = false
    var badge: String {
        switch tool {
        case .github: extended ? "README" : "Repository"
        case .wikipedia: extended ? "Article extract" : "Wikipedia snippet"
        default: "Web snippet"
        }
    }
}

struct WorkspaceDiscovery: Sendable {
    var sources: [WorkspaceSource] = []
    var unavailable: [String] = []
    var query = ""
    var scope: WorkspaceScope = .overview

    /// Searching is a separate, explicit action. Neither a model nor a web
    /// page can choose a network destination, query or follow-up search.
    static func find(query raw: String, scope: WorkspaceScope, using search: any AtlasSearchProviding) async throws -> Self {
        let query = try AtlasSearchQuery.validate(raw)
        try Task.checkCancellation()
        let batches = await withTaskGroup(of: (AtlasResearchTool, [AtlasSearchHit]?).self) { group in
            for tool in scope.tools {
                group.addTask {
                    guard !Task.isCancelled else { return (tool, nil) }
                    return (tool, try? await search.search(tool: tool, query: query))
                }
            }
            var batches: [AtlasResearchTool: [AtlasSearchHit]] = [:]
            for await (tool, result) in group { batches[tool] = result }
            return batches
        }
        try Task.checkCancellation()
        var result = Self(query: query, scope: scope)
        result.unavailable = scope.tools.filter { batches[$0] == nil }.map(\.service)
        var seen = Set<String>()
        // Round-robin by rank, independent of response timing. Prefer the
        // direct provider when it can supply a longer article or README.
        for index in 0..<5 {
            for tool in scope.tools {
                guard let hits = batches[tool], hits.indices.contains(index) else { continue }
                let hit = hits[index]
                guard hit.source.publicURL != nil, !hit.excerpt.isEmpty else { continue }
                let key = canonical(hit.source.url)
                let source = WorkspaceSource(tool: tool, hit: hit, extended: tool == .github && hit.source.url.fragment == "readme")
                if seen.insert(key).inserted {
                    result.sources.append(source)
                } else if tool != .web, let old = result.sources.firstIndex(where: { canonical($0.id) == key && $0.tool == .web }) {
                    result.sources[old] = source
                }
            }
        }
        result.sources = Array(result.sources.prefix(10))
        return result
    }

    private static func canonical(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.fragment = nil
        parts.host = parts.host?.lowercased()
        if parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.host == "github.com" { parts.path = parts.path.lowercased() }
        if let items = parts.queryItems {
            let cleaned = items.filter { !$0.name.lowercased().hasPrefix("utm_") }
            parts.queryItems = cleaned.isEmpty ? nil : cleaned
        }
        return parts.string ?? url.absoluteString
    }

    /// Only user-selected provider hits qualify. No arbitrary result URL is fetched.
    static func expand(_ selected: [WorkspaceSource], using search: any AtlasSearchProviding) async throws -> [WorkspaceSource] {
        guard (1...5).contains(selected.count) else { throw AssistantError.api("Choose between one and five sources.") }
        try Task.checkCancellation()
        let enriched = await withTaskGroup(of: (Int, WorkspaceSource).self) { group in
            for (index, source) in selected.enumerated() where !source.extended && source.tool != .web {
                group.addTask {
                    var updated = source
                    guard !Task.isCancelled, let url = source.hit.source.publicURL, url.scheme == "https" else { return (index, updated) }
                    let extra: String?
                    var passages: [String] = []
                    switch source.tool {
                    case .github where url.host == "github.com":
                        guard let repository = AtlasSearchQuery.repository(source.hit.source.title),
                              url.path == "/" + repository else { return (index, updated) }
                        let readme = try? await search.search(tool: .github, query: repository).first
                        extra = readme?.source.url.absoluteString == "https://github.com/\(repository)#readme" ? readme?.excerpt : nil
                        passages = readme?.passages ?? []
                    case .wikipedia where url.host == "en.wikipedia.org" && url.path.hasPrefix("/wiki/"):
                        extra = try? await search.articleExtract(title: source.hit.source.title)
                    default: extra = nil
                    }
                    guard let extra, !extra.isEmpty else { return (index, updated) }
                    let text = source.tool == .github ? "\(AppleTextBudget.prefix(source.hit.excerpt, bytes: 160)). \(extra)" : extra
                    if var combined = AtlasSearchHit(title: source.hit.source.title, url: url, excerpt: text, limit: 3_800) {
                        combined.passages = passages
                        updated.hit = combined
                        updated.extended = true
                    }
                    return (index, updated)
                }
            }
            var ordered = selected
            for await (index, result) in group { ordered[index] = result }
            return ordered
        }
        try Task.checkCancellation()
        return enriched
    }
}

struct WorkspaceResearch {
    var question = ""
    var separateTerms = false
    var keywords = ""
    var scope: WorkspaceScope = .overview
    var discovery: WorkspaceDiscovery?
    var selected: Set<URL> = []
    var report: WorkspaceDocument?
    var reportProvider: AssistantProvider?
    var reportSources: [WorkspaceSource] = []
    var evidence = ""
    var query: String {
        (separateTerms ? keywords : question).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var current: Bool { discovery?.query == query && discovery?.scope == scope }
    var chosen: [WorkspaceSource] { current ? discovery?.sources.filter { selected.contains($0.id) } ?? [] : [] }

    mutating func toggle(_ id: URL) {
        guard discovery?.sources.contains(where: { $0.id == id }) == true else { return }
        if selected.remove(id) == nil && selected.count < 5 { selected.insert(id) }
    }
}
