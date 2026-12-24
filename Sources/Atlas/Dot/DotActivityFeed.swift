import Foundation

/// A live projection of the two stores. Holding only the selected ID allows
/// sign-out to remove the corresponding Pi data while Activity is visible.
enum DotActivityItem: Identifiable {
    enum ID: Hashable { case mac(UUID), pi(UUID), result(UUID) }
    case mac(DotJob)
    case pi(DotCloudJob, DotCloudOutput?)
    case result(DotCloudOutput)

    var id: ID {
        switch self {
        case .mac(let job): .mac(job.id)
        case .pi(let job, _): .pi(job.id)
        case .result(let output): .result(output.id)
        }
    }

    var title: String {
        switch self {
        case .mac(let job): job.prompt
        case .pi(let job, _): job.prompt
        case .result(let output): output.prompt
        }
    }

    var date: Date {
        switch self {
        case .mac(let job): job.lastRun ?? job.nextRun
        case .pi(let job, let output): [job.lastRun, output?.createdAt].compactMap { $0 }.max() ?? job.nextRun
        case .result(let output): output.createdAt
        }
    }

    var badge: String {
        switch self {
        case .mac(let job):
            return badge(at: job.anchor, cadence: job.cadence, fallback: job.reminder ? "⏰" : "✨")
        case .pi(let job, _):
            return badge(at: job.nextRun, cadence: job.cadence, fallback: job.kind == .reminder ? "⏰" : "🔎")
        case .result: return "📄"
        }
    }

    private func badge(at time: Date, cadence: DotCadence, fallback: String) -> String {
        if cadence == .daily && (5..<12).contains(Calendar.current.component(.hour, from: time)) { return "🌅" }
        return fallback
    }

    var isTask: Bool {
        if case .result = self { return false }
        return true
    }

    static func items(mac: [DotJob], pi: [DotCloudJob], outputs: [DotCloudOutput]) -> [Self] {
        // Show each recurring watch once. Older results stay searchable.
        let latest = Dictionary(outputs.map { ($0.jobID, $0) }, uniquingKeysWith: {
            $0.createdAt >= $1.createdAt ? $0 : $1
        })
        let ids = Set(pi.map(\.id))
        return mac.map(Self.mac) + pi.map { .pi($0, latest[$0.id]) }
            + outputs.filter { !ids.contains($0.jobID) }.map(Self.result)
    }

    struct Day: Identifiable {
        let id: Date
        let label: String
        let items: [DotActivityItem]
    }

    static func days(_ items: [Self], now: Date = .now, calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: now)
        let groups = Dictionary(grouping: items) { calendar.startOfDay(for: $0.date) }
        // Today, then upcoming tasks, then earlier activity.
        return groups.keys.sorted { a, b in
            if a >= today && b >= today { return a < b }
            return a > b
        }.map { day in
            let label: String
            switch calendar.dateComponents([.day], from: today, to: day).day {
            case 0: label = "Today"
            case 1: label = "Tomorrow"
            case -1: label = "Yesterday"
            default: label = day.formatted(date: .abbreviated, time: .omitted)
            }
            let ordered = (groups[day] ?? []).sorted { day > today ? $0.date < $1.date : $0.date > $1.date }
            return Day(id: day, label: label, items: ordered)
        }
    }

    static func search(_ messages: [AssistantMessage], outputs: [DotCloudOutput], query: String) -> [AssistantMessage] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let updates = outputs.map {
            AssistantMessage(id: $0.id, role: .tool, content: $0.text, createdAt: $0.createdAt, contextTitle: $0.prompt)
        }
        return (messages + updates).filter {
            !$0.content.isEmpty && (term.isEmpty || $0.content.localizedCaseInsensitiveContains(term)
                || $0.contextTitle?.localizedCaseInsensitiveContains(term) == true)
        }.sorted { $0.createdAt > $1.createdAt }
    }
}
