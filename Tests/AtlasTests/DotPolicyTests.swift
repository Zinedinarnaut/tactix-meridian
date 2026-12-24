import Foundation
import Testing
@testable import Atlas

@Suite("Dot local scheduling and memory policy")
struct DotPolicyTests {
    private func job(_ time: Date, key: UUID? = nil, cadence: DotCadence = .daily,
                     reminder: Bool = false, calculator: Bool = false) -> DotJob {
        .init(prompt: "Test", provider: .groq, credentialID: key, at: time, cadence: cadence,
              options: .init(tool: calculator ? .calculator : .none), reminder: reminder)
    }

    @Test func tiesAndInactiveJobs() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var jobs = [job(now), job(now), job(now.addingTimeInterval(-1))]
        #expect(DotPolicy.next(in: []) == nil)
        #expect(DotPolicy.next(in: jobs) == 2)
        jobs[2].paused = true
        #expect(DotPolicy.next(in: jobs) == 0)
        jobs[0].paused = true
        #expect(DotPolicy.next(in: jobs) == 1)
        jobs[1].paused = true
        #expect(DotPolicy.next(in: jobs) == nil)
    }

    @Test func rejectProviderAndKeyChangesWithoutRecordingRun() {
        let now = Date.now
        let key = UUID()
        var scheduled = job(now, key: key)
        #expect(!DotPolicy.claim(&scheduled, at: now, provider: .apple, credentialID: key))
        #expect(scheduled.paused && scheduled.lastRun == nil)
        var rotated = job(now, key: key)
        #expect(!DotPolicy.claim(&rotated, at: now, provider: .groq, credentialID: UUID()))
        #expect(rotated.paused && rotated.lastError != nil && rotated.lastRun == nil)
        var missing = job(now)
        #expect(!DotPolicy.claim(&missing, at: now, provider: .groq, credentialID: nil))
    }

    @Test func localRunsAndManualRunsPreserveSchedule() {
        let now = Date.now
        var reminder = job(now, cadence: .once, reminder: true)
        #expect(DotPolicy.claim(&reminder, at: now, provider: .apple, credentialID: nil))
        #expect(reminder.paused && reminder.lastRun == now)
        let due = now.addingTimeInterval(600)
        var early = job(due, calculator: true)
        early.paused = true
        #expect(DotPolicy.claim(&early, at: now, provider: .apple, credentialID: nil))
        #expect(early.nextRun == due && early.paused && early.lastRun == now)
    }

    @Test func advancesOnceAcrossSydneyDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let due = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 2, hour: 9)))
        let now = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 4, hour: 8)))
        let expected = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 4, hour: 9)))
        let key = UUID()
        var recurring = job(due, key: key)
        #expect(DotPolicy.claim(&recurring, at: now, provider: .groq, credentialID: key, calendar: calendar))
        #expect(!recurring.paused && recurring.nextRun == expected && recurring.lastRun == now)
    }

    @Test func ranksOnlyMatchesAcrossUnicodeAndWordBoundaries() {
        let notes = ["Café & Swift", "swift\nSWIFT swift", "🚀", "CAFE\u{301}", "token=blocked", "unrelated"]
        #expect(DotPolicy.relevant(notes, to: "Swift café?") == [notes[0], notes[3], notes[1]])
        #expect(DotPolicy.relevant(notes, to: "is it?") == [])
        #expect(DotPolicy.relevant([], to: "") == [])
        let maximum = (0..<50).map { "Note \($0)" }
        #expect(DotPolicy.relevant(maximum, to: "Note") == ["Note 49", "Note 48", "Note 47"])
    }
}
