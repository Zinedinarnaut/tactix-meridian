import Foundation

/// Accept navigation only from an explicit, single-line request in chat.
/// The user's URL or search words are the only source of a destination.
enum DotNavigation: Equatable {
    case start, blocked, page(URL), search(URL), followUp(SearchProvider)
    private static let sites = [
        "youtube": "www.youtube.com", "yt": "www.youtube.com", "youtube music": "music.youtube.com",
        "github": "github.com", "gitlab": "gitlab.com", "google": "www.google.com", "google maps": "maps.google.com",
        "gmail": "mail.google.com", "google drive": "drive.google.com", "reddit": "www.reddit.com",
        "wikipedia": "en.wikipedia.org", "wiki": "en.wikipedia.org", "wikipedia.org": "en.wikipedia.org",
        "duckduckgo": "duckduckgo.com", "bing": "www.bing.com", "stackoverflow": "stackoverflow.com",
        "stack overflow": "stackoverflow.com", "apple": "www.apple.com", "openai": "openai.com",
        "linkedin": "www.linkedin.com", "instagram": "www.instagram.com", "facebook": "www.facebook.com",
        "twitter": "x.com", "x": "x.com", "twitch": "www.twitch.tv", "tiktok": "www.tiktok.com",
        "spotify": "open.spotify.com", "seek": "www.seek.com.au", "amazon": "www.amazon.com",
        "ebay": "www.ebay.com", "netflix": "www.netflix.com", "discord": "discord.com"
    ]

    static func parse(_ raw: String, provider: SearchProvider = .duckDuckGo, assistantName: String = "Clare") -> Self? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 2200, !input.contains(where: \.isNewline) else { return nil }
        let name = NSRegularExpression.escapedPattern(for: assistantName)
        let text = input.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:(?:hey|hi)[, ]+)?(?:\#(name)|dot)[, ]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:(?:hey|can you|could you|would you|will you|can we|please|pls|just|i want (?:you )?to|i['’]d like (?:you )?to|in (?:your|the) (?:(?:cloud|pi) )?browser)[, ]+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:open|launch|use|start|pull up) (?:a |your |the )?(?:(?:cloud|pi) )?browser(?:,? (?:and then|and|then|to)|,) "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:[, ]+(?:please|pls|for me|in (?:your|the) (?:(?:cloud|pi) )?browser|on the pi|(?:on|in) dot cloud|in a new tab))+(?:[.!?])?$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!,?"))
        // A pronoun alone is not a meaningful external search. Offer the
        // last direct question locally, with an explicit editable review.
        if text.wholeMatch(of: #/(?i)(?:(?:search(?: for| up| the web for)?|look up|google) (?:it|that|this)|(?:look|search) (?:it|that|this) up)/#) != nil {
            return .followUp(text.lowercased().hasPrefix("google ") ? .google : provider)
        }
        if let m = text.wholeMatch(of: #/(?i)(?:search(?: for| up)?|look up|find) (.+?) (?:on|using|via) (.+)/#) {
            return lookup(String(m.2), terms: String(m.1), provider: provider)
        }
        if let m = text.wholeMatch(of: #/(?i)search (?:on )?(.+?) for (.+)/#) {
            return lookup(String(m.1), terms: String(m.2), provider: provider)
        }
        if let m = text.wholeMatch(of: #/(?i)(?:search(?: for| up| the web for)?|look up|google) (.+)/#) {
            return lookup(text.lowercased().hasPrefix("google ") ? "google" : "web", terms: String(m.1), provider: provider)
        }
        guard let m = text.wholeMatch(of: #/(?i)(?:open(?: up)?|load(?: up)?|visit|browse(?: to)?|(?:head|go|hop|jump|switch) (?:over to|to|onto|on to|on)|(?:take|get|bring|send) me (?:to|onto)|pull up|navigate to|launch|bring up|show me the website for|show me|check out) (.+)/#) else { return nil }
        var target = String(m.1).trimmingCharacters(in: .whitespaces)
        if let split = target.wholeMatch(of: #/(?i)(.+?),? (?:and |then |and then )(?:search(?: for| up)?|look up|find) (.+)/#) {
            return lookup(String(split.1), terms: String(split.2), provider: provider)
        }
        if ["your browser", "the browser", "a browser", "my browser", "browser", "a new tab", "the cloud browser", "cloud browser", "the pi browser", "pi browser"].contains(target.lowercased()) {
            return .start
        }
        target = target.replacingOccurrences(of: #"(?i)^the (?:site|website) (?:for )?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i) (?:website|homepage|home page)$"#, with: "", options: .regularExpression)
        // Never send an unrecognized address to a search engine.
        if let url = AddressResolver.directURL(target) {
            return allowed(url) ? .page(url) : .blocked
        }
        if let host = sites[target.lowercased()], let url = URL(string: "https://\(host)/") {
            return .page(url)
        }
        // “Show me how ...” and “go on with ...” are ordinary conversation.
        if text.lowercased().hasPrefix("show me "), !text.lowercased().hasPrefix("show me the website for ") { return nil }
        if target.lowercased().hasPrefix("with ") { return nil }
        guard validName(target) else { return .blocked }
        if target.range(of: #"(?i)^(my |our |the file|this |that |a file|settings$|history$|it$|downloads$|bookmarks$|tabs$)"#, options: .regularExpression) != nil { return nil }
        return lookup("web", terms: target, provider: provider)
    }

    private static func allowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.hasSuffix(".ts.net"),
              !host.hasSuffix(".test"), !host.hasSuffix(".example"), !host.hasSuffix(".localdomain"),
              url.user == nil, url.password == nil else { return false }
        return DotBrowserPolicy.allowed(url)
    }

    private static func validName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 96, !name.lowercased().contains("ctos_"),
              name.range(of: #"(?i)\b(?:localhost|password|token|secret|bearer|cookie)\b|\b(?:and|then)\s+(?:click|sign|log|type|enter|buy|send|post)"#, options: .regularExpression) == nil else { return false }
        return name.range(of: #"^[\p{L}\p{N} '&+_-]+$"#, options: .regularExpression) != nil
    }

    static func reviewedSearch(_ terms: String, provider: SearchProvider) -> URL? {
        guard case .search(let url) = lookup("web", terms: terms, provider: provider) else { return nil }
        return url
    }

    private static func lookup(_ site: String, terms: String, provider: SearchProvider) -> Self {
        guard let query = try? AtlasSearchQuery.validate(terms), !query.lowercased().contains("ctos_"),
              !query.contains("://"), !query.lowercased().contains("localhost"),
              query.range(of: #"(?i)\b\d{1,3}(?:\.\d{1,3}){3}\b|\.(?:local|internal|home|lan|arpa|ts\.net|localdomain)\b"#, options: .regularExpression) == nil else { return .blocked }
        let name = site.lowercased()
        if ["web", "the web", "internet", "the internet"].contains(name) {
            return .search(provider.url(for: query))
        }
        let host = sites[name] ?? name
        guard let siteURL = AddressResolver.directURL(host), allowed(siteURL),
              let domain = siteURL.host?.lowercased() else {
            return validName(name) && validName(terms) ? .search(provider.url(for: site + " " + query)) : .blocked
        }
        let path: String, parameter: String
        switch domain {
        case "youtube.com", "www.youtube.com": (path, parameter) = ("/results", "search_query")
        case "github.com", "www.google.com", "google.com", "www.bing.com", "stackoverflow.com", "www.reddit.com", "reddit.com":
            (path, parameter) = ("/search", "q")
        case "en.wikipedia.org": (path, parameter) = ("/w/index.php", "search")
        default: return .search(provider.url(for: "site:\(domain) " + query))
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = domain
        components.path = path
        components.queryItems = [.init(name: parameter, value: query)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url, allowed(url) else { return .blocked }
        return .search(url)
    }
}
