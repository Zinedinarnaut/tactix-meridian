import Foundation

/// A short-lived view of date stamps already held by this profile. No URLs,
/// prompts or extra analytics records are needed to draw the graphs.
struct ProfileActivity {
    enum Metric: CaseIterable {
        case history, bookmarks, chats, memories
    }

    enum Range: Int, CaseIterable {
        case week = 7, month = 30, quarter = 90
    }

    struct Day: Identifiable {
        let id: Int
        let date: Date
        var count = 0
    }

    struct Series {
        let total: Int
        let days: [Day]
        var inRange: Int { days.reduce(0) { $0 + $1.count } }
    }

    let series: [Metric: Series]

    /// A missing series means the vault isn't available. An empty unlocked
    /// library still has a count of zero on each day, including today.
    init(dates: [Metric: [Date]?], range: Range, now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        let days = (0..<range.rawValue).compactMap { index -> Day? in
            guard let day = calendar.date(byAdding: .day, value: index - range.rawValue + 1, to: today) else { return nil }
            return Day(id: index, date: calendar.startOfDay(for: day))
        }
        var indices: [Date: Int] = [:]
        for (index, day) in days.enumerated() { indices[day.date] = index }
        let first = days.first?.date ?? today
        series = dates.compactMapValues { entries in
            guard let entries else { return nil }
            var buckets = days
            for date in entries where date >= first && date <= now {
                if let index = indices[calendar.startOfDay(for: date)] { buckets[index].count += 1 }
            }
            return Series(total: entries.count, days: buckets)
        }
    }
}
