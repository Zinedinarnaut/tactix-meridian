import SwiftUI

private enum AtlasCitationKey: EnvironmentKey {
    static let defaultValue: [URL?] = []
}

extension EnvironmentValues {
    var atlasCitations: [URL?] {
        get { self[AtlasCitationKey.self] }
        set { self[AtlasCitationKey.self] = newValue }
    }
}

/// Shared Mac and iPhone controls. Only effort persists across submissions.
struct AtlasResearchControls: View {
    let assistant: AssistantStore
    @Binding var options: ResearchOptions
    let submit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effort: ReasoningEffort { assistant.configuration.reasoningEffort }
    private var tool: AtlasResearchTool { options.tool }
    private var pillHeight: CGFloat {
        #if os(iOS)
        36
        #else
        28
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                choices(compact: false).fixedSize(horizontal: true, vertical: false)
                choices(compact: true)
            }
            if tool.searches {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(tool == .github ? "Keywords or owner/repo" : "Search keywords (optional)",
                                  text: $options.keywords)
                            .textFieldStyle(.plain).autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never).submitLabel(.search)
                            #endif
                            .onSubmit(submit).accessibilityIdentifier("assistant.search-terms")
                        if !options.keywords.isEmpty {
                            Button { options.keywords = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain).accessibilityLabel("Clear keywords")
                        }
                    }.font(.callout).padding(.horizontal, 10).frame(minHeight: pillHeight + 4)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    Text(options.keywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "\(tool.service) will search your message once."
                         : "\(tool.service) receives only these keywords.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if options.swarm {
                Text("Two reviews and one answer · 3 cloud requests")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if tool == .calculator {
                Text("On this device · Try (48 + 12) × 15%")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: tool)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: options.swarm)
    }

    private func choices(compact: Bool) -> some View {
        HStack(spacing: 6) {
            if tool != .calculator {
                ResearchPicker(title: "GPT-OSS reasoning", choices: ReasoningEffort.allCases,
                               current: effort, name: { "\($0.title) · \($0.rawValue.capitalized)" },
                               icon: { $0.symbol }, select: assistant.chooseEffort) {
                    pill(effort.title, icon: effort.symbol, active: effort != .low, compact: compact)
                }.accessibilityIdentifier("assistant.reasoning")
                    .accessibilityLabel("Reasoning, \(effort.title)")
            }
            ResearchPicker(title: "Tools for this message", choices: AtlasResearchTool.allCases,
                           current: tool, name: toolName, icon: { $0.symbol }, select: choose) {
                pill(tool.title, icon: tool.symbol, active: tool != .none, compact: compact)
            }.accessibilityIdentifier("assistant.tools")
                .accessibilityLabel(tool == .none ? "Research tools" : "Tool, \(tool.title)")
            if tool != .calculator {
                Button { options.swarm.toggle() } label: {
                    pill("Swarm", icon: "person.2", active: options.swarm, compact: compact, menu: false)
                }.buttonStyle(.plain).accessibilityIdentifier("assistant.swarm")
                    .accessibilityLabel("Agent swarm").accessibilityValue(options.swarm ? "On" : "Off")
                    .help("Run two specialists in parallel, then combine their findings")
            }
        }
    }

    private func choose(_ newValue: AtlasResearchTool) {
        if newValue != tool { options.keywords = "" }
        options.tool = newValue
        if newValue == .calculator { options.swarm = false }
    }

    private func toolName(_ tool: AtlasResearchTool) -> String {
        switch tool {
        case .none: "No tool"
        case .web: "Web search · DuckDuckGo"
        case .github: "GitHub · Projects or README"
        case .wikipedia: "Wikipedia"
        case .calculator: "Calculator · On this device"
        }
    }

    private func pill(_ title: String, icon: String, active: Bool, compact: Bool, menu: Bool = true) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            if !compact { Text(title).lineLimit(1) }
            if menu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.7) }
            else if active { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 10).frame(minHeight: pillHeight)
        .foregroundStyle(active ? Color.accentColor : Color.primary.opacity(0.76))
        .background((active ? Color.accentColor : Color.primary).opacity(active ? 0.11 : 0.045), in: Capsule())
        .overlay(Capsule().stroke(active ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06), lineWidth: 0.5))
        .contentShape(Capsule())
    }
}

private struct ResearchPicker<Item: Hashable, Content: View>: View {
    let title: String
    let choices: [Item]
    let current: Item
    let name: (Item) -> String
    let icon: (Item) -> String
    let select: (Item) -> Void
    @ViewBuilder var label: () -> Content

    #if os(macOS)
    @State private var presented = false
    @State private var hovered: Item?
    #endif

    var body: some View {
        #if os(macOS)
        Button { hovered = nil; presented.toggle() } label: { label() }
            .buttonStyle(.plain).popover(isPresented: $presented) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                    ForEach(choices, id: \.self) { option in
                        Button { presented = false; select(option) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: icon(option)).foregroundStyle(.secondary).frame(width: 16)
                                Text(name(option))
                                Spacer()
                                if current == option {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                                }
                            }.font(.system(size: 12.5)).padding(.horizontal, 10).frame(height: 32)
                                .background(Color.primary.opacity(hovered == option ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).onHover { hovered = $0 ? option : nil }
                    }
                }.padding(6).frame(width: 264)
            }
        #else
        Menu {
            Section(title) {
                ForEach(choices, id: \.self) { option in
                    Button { select(option) } label: {
                        Label(name(option), systemImage: current == option ? "checkmark" : icon(option))
                    }
                }
            }
        } label: { label() }.buttonStyle(.plain)
        #endif
    }
}

struct AtlasThinkingStatus: View {
    let status: String?
    let started: Date

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(status ?? "Thinking…").font(.callout)
            TimelineView(.periodic(from: started, by: 1)) { tick in
                Text("\(max(0, Int(tick.date.timeIntervalSince(started))))s").font(.caption.monospacedDigit())
            }
        }.foregroundStyle(.secondary).padding(.vertical, 7)
    }
}

/// Ordinals always refer to the original search receipt. A missing or unsafe
/// archived entry must never shift a different destination under its number.
struct AtlasSourcePreview: Identifiable {
    let number: Int
    var id: Int { number }
    let url: URL
    let host: String
    let path: String
    let title: String

    init?(_ source: ResearchSource, number: Int) {
        guard number > 0, let link = source.publicURL, let domain = link.host?.lowercased() else { return nil }
        self.number = number
        url = link
        host = domain.hasPrefix("www.") ? String(domain.dropFirst(4)) : domain
        // Retain the exact destination for navigation, but keep tracking
        // parameters and fragment text out of the card, tooltip and VoiceOver.
        let displayPath = AtlasSearchHit.clean(link.path, limit: 240)
        path = displayPath == "/" ? "" : displayPath
        var label = AtlasSearchHit.clean(source.title, limit: 180)
        if label.isEmpty || label.lowercased() == host || label.lowercased().hasPrefix("https://") ||
            label.lowercased().hasPrefix("http://") {
            label = path.split(separator: "/").last.map { String($0).replacingOccurrences(of: "_", with: " ") } ?? host
        }
        title = label
    }

    /// Bring cited results forward without inventing links from the answer.
    static func ordered(_ sources: [ResearchSource], citedNumbers: [Int]) -> [Self] {
        var seen = Set<Int>()
        return (citedNumbers + (0..<sources.count).map { $0 + 1 }).compactMap { number in
            guard number > 0, number <= sources.count, seen.insert(number).inserted else { return nil }
            return Self(sources[number - 1], number: number)
        }
    }
}

/// Draw from the verified host alone. No favicon service or page request is
/// involved when an answer appears, including when opening saved conversations.
struct AtlasSourceMark: View {
    let host: String
    let size: CGFloat

    private func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

    private var tile: (Color, String?) {
        if matches("github.com") { return (Color(white: 0.13), "chevron.left.forwardslash.chevron.right") }
        if matches("wikipedia.org") { return (.white, nil) }
        if matches("swift.org") { return (Color(red: 0.93, green: 0.29, blue: 0.12), "swift") }
        if matches("apple.com") { return (Color(white: 0.2), "apple.logo") }
        if matches("youtube.com") || host == "youtu.be" { return (Color(red: 0.85, green: 0.07, blue: 0.12), "play.fill") }
        // Swift's randomized hashValue would change the colour on every launch.
        let hue = host.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
        return (Color(hue: Double(hue) / 360, saturation: 0.63, brightness: 0.58), nil)
    }

    var body: some View {
        let (color, icon) = tile
        let shape = RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
        ZStack {
            shape.fill(color)
            if let icon {
                Image(systemName: icon).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
            } else if matches("wikipedia.org") {
                Text("W").font(.system(size: size * 0.63, design: .serif)).foregroundStyle(.black)
            } else {
                Text(verbatim: String(host.prefix(1)).uppercased())
                    .font(.system(size: size * 0.55, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct AtlasResearchSources: View {
    let receipt: ResearchReceipt
    var citedNumbers: [Int] = []
    let openLink: (URL) -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let previews = AtlasSourcePreview.ordered(receipt.sources, citedNumbers: citedNumbers)
        VStack(alignment: .leading, spacing: 6) {
            if receipt.tool == .calculator {
                Label("Calculated on this device", systemImage: receipt.tool.symbol)
            }
            if receipt.swarm && receipt.specialistsCompleted == 2 {
                Label("Swarm · Analyst and reviewer", systemImage: "person.2")
            }
            if !previews.isEmpty {
                if previews.count > 1 {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            heading(previews.count)
                            Spacer(minLength: 2)
                            Text(expanded ? "Show less" : previews.count > 2 ? "Show all" : "Details")
                                .lineLimit(1)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .frame(minHeight: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Hide source details" : "Show all \(previews.count) sources")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else {
                    heading(previews.count)
                }
                if !expanded && previews.count > 1 && !typeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            ForEach(previews.prefix(2)) { item in
                                AtlasSourceCard(item: item, details: false, openLink: openLink)
                            }
                        }.frame(idealWidth: 448)
                        cards(previews.prefix(2), details: false)
                    }
                } else {
                    cards(previews[...], details: true)
                }
            }
        }.font(.caption.weight(.medium))
    }

    private func heading(_ count: Int) -> some View {
        HStack(spacing: 5) {
            Text(count == 1 ? "Source" : "Sources").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if count > 1 {
                Text("\(count)").font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
        }.accessibilityHint(receipt.tool == .none ? "Skill" : receipt.tool.service)
    }

    private func cards(_ items: ArraySlice<AtlasSourcePreview>, details: Bool) -> some View {
        VStack(spacing: 6) {
            ForEach(items) { item in
                AtlasSourceCard(item: item, details: details, openLink: openLink)
            }
        }
    }
}

private struct AtlasSourceCard: View {
    let item: AtlasSourcePreview
    let details: Bool
    let openLink: (URL) -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button { openLink(item.url) } label: {
            HStack(spacing: 9) {
                AtlasSourceMark(host: item.host, size: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.title)
                        .font(.callout.weight(.medium)).foregroundStyle(.primary)
                        .lineLimit(details ? 3 : 2)
                    HStack(spacing: 0) {
                        Text(verbatim: item.host).layoutPriority(1)
                        if !item.path.isEmpty && (details || item.path != "/" + item.title) {
                            Text(verbatim: item.path)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text("\(item.number)").font(.caption.monospacedDigit().weight(.semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(hovered ? Color.accentColor : Color.secondary)
                .fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(Color.primary.opacity(hovered ? 0.09 : 0.045), in: shape)
            .overlay(shape.strokeBorder(hovered ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 0.75))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(item.title + "\n" + item.host + item.path)
        .accessibilityLabel("Source \(item.number), \(item.title), \(item.host)\(item.path)")
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("assistant.source.\(item.number)")
    }
}
