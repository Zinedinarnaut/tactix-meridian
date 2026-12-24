import Foundation
import Testing
@testable import Atlas

@Suite("Mac profile activity")
struct ProfileActivityTests {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return result
    }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
    }

    @Test("The spring clock change keeps two records on the same local day")
    func localBoundaries() throws {
        let snapshot = ProfileActivity(dates: [
            .history: [date(1, 23), date(2), date(4), date(4, 23), date(5), date(8, 12), date(8, 14)],
            .bookmarks: [date(4, 14)]
        ], range: .week, now: date(8, 12), calendar: calendar)
        let history = try #require(snapshot.series[.history])
        #expect(history.total == 7)
        #expect(history.inRange == 5)
        #expect(history.days.map(\.count) == [1, 0, 2, 1, 0, 0, 1])
        #expect(history.days.first?.date == date(2))
        #expect(history.days.last?.date == date(8))
        #expect(snapshot.series[.bookmarks]?.days.map(\.count) == [0, 0, 1, 0, 0, 0, 0])
    }

    @Test("Locked series remain unknown while an unlocked empty series shows zero")
    func lockedAndEmpty() throws {
        let snapshot = ProfileActivity(dates: [.history: nil, .bookmarks: nil, .chats: [], .memories: [date(1)]],
                                       range: .month, now: date(8), calendar: calendar)
        #expect(snapshot.series[.history] == nil && snapshot.series[.bookmarks] == nil)
        let chats = try #require(snapshot.series[.chats])
        #expect(chats.total == 0 && chats.inRange == 0 && chats.days.count == 30)
        #expect(snapshot.series[.memories]?.inRange == 1)
    }

    @Test("The range controls the chart without changing the saved total")
    func periods() throws {
        let entries = [date(1), date(4), date(8)]
        for period in ProfileActivity.Range.allCases {
            let snapshot = ProfileActivity(dates: [.chats: entries], range: period, now: date(8), calendar: calendar)
            let series = try #require(snapshot.series[.chats])
            #expect(series.total == 3)
            #expect(series.days.count == period.rawValue)
            #expect(series.inRange == (period == .week ? 2 : 3))
            #expect(series.days.map(\.id) == Array(0..<period.rawValue))
        }
    }
}
