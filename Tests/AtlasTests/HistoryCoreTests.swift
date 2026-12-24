import Foundation
import Testing
@testable import Atlas

@Suite("Smart History index")
struct HistoryCoreTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func sample(_ count: Int) -> [LibraryEntry] {
        let topics = ["Café repository", "Swift architecture", "Travel plans", "Learn C++",
                      "東京", "macOS setup", "News", "Local music", "Photos", "Rust reference"]
        return (0..<count).map { n in
            LibraryEntry(title: "\(topics[n % topics.count]) \(n)",
                         url: "https://docs\(n % 7).example.test/guide/\(n)/native%20browser",
                         date: now.addingTimeInterval(-Double(n / 2) * 1733))
        }
    }

    private func same(_ a: [SmartHistorySearch.Day], _ b: [SmartHistorySearch.Day]) -> Bool {
        a.elementsEqual(b) { $0.id == $1.id && $0.entries == $1.entries }
    }

    @Test func matchesCalendarUnicodeAndTypingRules() {
        var visits = sample(257)
        visits[64].title = "Fullwidth ＡＴＬＡＳ cafe\u{301}"
        visits[65].title = "control\0character"
        visits[128].url = "https://example.test/C%2B%2B/bad%QZ"
        visits[200].title = "Straße Über 🚲"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        var cache = HistoryQueryCache()
        for text in ["", "a", "site:example.test", "today", "after 5 pm native", "last 7 days music",
                     "docs2 rust", "cafe repositroy", "ＣＡＦＥ", "swift archtecture", "東京", "😀", "🚲",
                     "atlas", "c++", "control\0character", "“cafe repository”", "\"native browser\"",
                     "\"rust refrence\"", "wronghost site:notexample.test", "example.test/guide/254",
                     "x", "strasse", "aBc", "rust before 5pm", "newz", "shortx", "missing"] {
            let query = SmartHistorySearch(text, now: now, calendar: calendar)
            #expect(same(cache.grouped(query, in: visits), query.grouped(visits)), "Query \(text.debugDescription)")
        }
    }

    @Test func snapshotChangesNeverReuseDeletedVisitsOrOldOffsets() {
        var rows = sample(129)
        let query = SmartHistorySearch("\"unique phrase\"", now: now)
        var cache = HistoryQueryCache()
        #expect(cache.grouped(query, in: rows).isEmpty)
        rows[126].title = "Unique phrase"
        #expect(cache.grouped(query, in: rows).first?.entries.first?.id == rows[126].id)
        rows.swapAt(1, 126)
        #expect(cache.grouped(query, in: rows).first?.entries.first?.id == rows[1].id)
        rows.remove(at: 1)
        #expect(cache.grouped(query, in: rows).isEmpty)
        #expect(cache.grouped(query, in: []).isEmpty)
        #expect(cache.grouped(query, in: sample(129)).isEmpty)
    }

    #if ATLAS_RUST_DOT
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func timing() throws {
        let visits = sample(3000)
        let inputs = ["rust", "swift", "archtecture", "site:docs2.example.test cafe", "repositroy",
                      "last 7 days music", "\"native browser\" photos", "learn C++", "not-present", "東京"]
        let queries = inputs.map { SmartHistorySearch($0, now: now) }
        typealias Days = [SmartHistorySearch.Day]
        func measure(_ call: () -> [Days]) -> (Double, [Days]) {
            let start = ContinuousClock.now
            let result = call()
            let time = start.duration(to: .now).components
            return (Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15, result)
        }
        var swift = [Double](), cold = [Double](), warm = [Double]()
        for round in 0..<13 {
            var cache = HistoryQueryCache()
            var scans: (Double, [Days]) = (0, [])
            func baseline() -> (Double, [Days]) { measure { queries.map { $0.grouped(visits) } } }
            if round.isMultiple(of: 2) { scans = baseline() }
            let initial = measure { queries.map { cache.grouped($0, in: visits) } }
            let repeated = measure { queries.map { cache.grouped($0, in: visits) } }
            if !round.isMultiple(of: 2) { scans = baseline() }
            try #require(scans.1.elementsEqual(initial.1, by: same))
            try #require(scans.1.elementsEqual(repeated.1, by: same))
            if round >= 2 {
                swift.append(scans.0)
                cold.append(initial.0)
                warm.append(repeated.0)
            }
        }
        print("HistoryCore visits=3000 queries=10 samples=11 SwiftMs=\(swift.sorted()[5]) RustWithBuildMs=\(cold.sorted()[5]) RustWarmMs=\(warm.sorted()[5])")
    }
    #endif
}
