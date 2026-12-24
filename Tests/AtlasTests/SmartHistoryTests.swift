import Foundation
import Testing
@testable import Atlas

@Suite("Local Smart History queries")
struct SmartHistoryTests {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Australia/Sydney")!
        value.firstWeekday = 2
        return value
    }

    private func date(_ day: Int, _ hour: Int, minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func visit(_ date: Date, host: String = "docs.github.com", title: String = "Café Repository") -> LibraryEntry {
        LibraryEntry(title: title, url: "https://\(host)/atlas/native%20browser", date: date)
    }

    private func lookup(_ query: String) -> SmartHistorySearch {
        SmartHistorySearch(query, now: date(13, 16), calendar: calendar)
    }

    @Test("Calendar days and previous weekdays respect local boundaries, including DST")
    func dates() {
        let query = lookup("show me the github pages I visited last Thursday after 3 pm")
        #expect(query.matches(visit(date(10, 15))))
        #expect(!query.matches(visit(date(10, 14, minute: 59))))
        #expect(!query.matches(visit(date(3, 19))))
        let yesterday = lookup("yesterday")
        #expect(yesterday.matches(visit(date(12, 0))))
        #expect(yesterday.matches(visit(date(12, 23, minute: 59))))
        #expect(!yesterday.matches(visit(date(13, 0))))
        let lastWeek = lookup("last week")
        #expect(lastWeek.matches(visit(date(6, 23))))
        #expect(!lastWeek.matches(visit(date(7, 0))))
        let sameWeekday = lookup("last Sunday")
        #expect(sameWeekday.matches(visit(date(6, 9))))
        #expect(!sameWeekday.matches(visit(date(13, 9))))
        let dst = SmartHistorySearch("yesterday", now: date(5, 12, month: 10), calendar: calendar)
        #expect(dst.matches(visit(date(4, 0, month: 10))))
        #expect(dst.matches(visit(date(4, 23, month: 10))))
        #expect(!dst.matches(visit(date(5, 0, month: 10))))
    }

    @Test("Local times, dates and site matching combine without matching lookalike hosts")
    func qualifiers() {
        let entry = visit(date(10, 17, minute: 15))
        #expect(lookup("site:github.com 2026-12-10 at 5:15pm").matches(entry))
        #expect(lookup("10/12/2026 before 6pm after 17:00").matches(entry))
        #expect(lookup("after:2026-12-09 before:2026-12-11 evening").matches(entry))
        #expect(!lookup("after 17:16").matches(entry))
        #expect(!lookup("before 5:15 pm").matches(entry))
        #expect(!lookup("this morning").matches(entry))
        #expect(lookup("last night").matches(visit(date(12, 22))))
        #expect(!lookup("site:github.com").matches(visit(date(10, 17), host: "notgithub.com")))
        #expect(!lookup("site:github.com").matches(visit(date(10, 17), host: "github.com.invalid")))
    }

    @Test("Small typing errors, folded accents, URL escapes and quoted phrases")
    func keywords() {
        let entry = visit(date(10, 17))
        #expect(lookup("CAFE respository").matches(entry))
        #expect(lookup("cafe repositroy").matches(entry))
        #expect(lookup("repsitory").matches(entry))
        #expect(lookup("“cafe repository” \"native browser\"").matches(entry))
        #expect(!lookup("\"repositroy\"").matches(entry))
        #expect(!lookup("“repository cafe”").matches(entry))
        #expect(!lookup("unrelated").matches(entry))
    }

    @Test("Visits group newest first, retaining repeated URLs and reflecting deletions")
    func groups() {
        let first = visit(date(5, 7)), second = visit(date(5, 15)), newest = visit(date(8, 18))
        let search = lookup("atlas")
        let days = search.grouped([first, newest, second])
        #expect(days.map(\.id) == [date(8,0), date(5,0)])
        #expect(days.flatMap(\.entries).map(\.id) == [newest.id, second.id, first.id])
        #expect(search.grouped([first, newest]).flatMap(\.entries).map(\.id) == [newest.id, first.id])
        #expect(search.grouped([]).isEmpty)
    }
}
