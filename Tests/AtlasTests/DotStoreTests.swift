import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Dot encrypted state, consent and scheduling")
struct DotStoreTests {
    @Test func restoresEncryptedDataAndCitationsButDoesNotReplayArchivedConversations() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        #expect(dot.rename("  Clover  "))
        #expect(dot.remember("Atlas browser project"))
        #expect(dot.send("public query", options: .init(tool: .github, keywords: "swiftlang/swift")))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("private message about my browser project"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.prompt.contains("Atlas browser project") == true)
        #expect(dot.unread == 2)
        dot.stop()
        for key in ["dot-chat", "dot-plan"] {
            let data = try Data(contentsOf: f.vault.recordURL(for: key))
            for text in ["Clover", "Atlas browser project", "private message"] { #expect(data.range(of: Data(text.utf8)) == nil) }
        }
        dot.start(assistant: f.store)
        #expect(dot.name == "Clover")
        #expect(dot.messages.count == 4 && dot.unread == 2)
        #expect(dot.messages[1].research?.sources.first?.title == "swiftlang/swift · README")
        dot.markRead()
        #expect(dot.send("follow up"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.history.isEmpty == true)
        #expect(f.apple.requests.last?.prompt.contains("Atlas browser project") == false)
        #expect(dot.unread == 1)
        #expect(dot.send("again"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.history.map(\.content) == ["follow up", "local-answer"])
        let otherVault = f.vault.scopedProfile(UUID())
        let other = DotStore(vault: otherVault)
        other.start(assistant: AssistantStore(defaults: f.defaults, vault: otherVault))
        #expect(other.needsSetup && other.name == "Dot" && other.memories.isEmpty && other.messages.isEmpty)
    }

    @Test func disablingAndClearingChatFromAnotherWindowPreservesPlansAndExplicitMemories() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let settings = AssistantStore(defaults: f.defaults, vault: f.vault)
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        #expect(dot.remember("chosen memory"))
        #expect(dot.schedule("chosen reminder", at: Date().addingTimeInterval(500), cadence: .once, reminder: true))
        #expect(dot.send("saved"))
        try await f.wait { !dot.isRunning }
        settings.configuration.saveConversationHistory = false
        #expect(dot.send("private"))
        try await f.wait { !dot.isRunning }
        #expect(dot.send("private follow up"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.history.map(\.content) == ["private", "local-answer"])
        #expect(dot.send("pending"))
        settings.configuration.saveConversationHistory = true
        try await f.wait { !dot.isRunning }
        #expect(dot.send("new"))
        try await f.wait { !dot.isRunning }
        #expect(f.apple.requests.last?.history.isEmpty == true)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.map(\.content) == ["new", "local-answer"])
        settings.clearConversationHistory()
        #expect(dot.messages.isEmpty)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.messages.isEmpty && dot.jobs.count == 1 && dot.memories.count == 1)
    }

    @Test func chatAndMemoryBoundariesIncludeProviderKeyAndAttachments() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        #expect(dot.remember("Apple only preference"))
        #expect(dot.send("local"))
        try await f.wait { !dot.isRunning }
        try await f.connect()
        #expect(dot.remember("Groq only preference"))
        let context = PageContext(title: "Public", url: "https://example.org", text: "EXCERPT")
        #expect(dot.send("summarize", attachment: context))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.context?.text == "EXCERPT")
        #expect(f.groq.requests.last?.history.isEmpty == true)
        // Use a topic present in both notes to exercise the provider boundary.
        #expect(dot.send("What is my preference?"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.history.isEmpty == true)
        #expect(f.groq.requests.last?.prompt.contains("Groq only") == true)
        #expect(f.groq.requests.last?.prompt.contains("Apple only") == false)
        try await f.connect()
        #expect(dot.send("What is my preference on this new key?"))
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.last?.prompt.contains("Groq only") == false)
        #expect(f.groq.requests.last?.history.isEmpty == true)
        let settings = AssistantStore(defaults: f.defaults, vault: f.vault)
        let count = f.groq.requests.count
        #expect(dot.send("visibility race", attachment: context))
        settings.setPageVisibility(false, for: "example.org")
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.count == count)
        #expect(!dot.send("blocked", attachment: context))
        #expect(!dot.schedule("api_key=example", at: Date.distantFuture, cadence: .once))
        #expect(!dot.remember("password: example"))
    }

    @Test func overdueReminderFiresOnceLocallyAndDoesNotRequireAModel() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        f.apple.availability = .unavailable("Offline")
        var date = Date.now
        let dot = DotStore(vault: f.vault, now: { date })
        dot.start(assistant: f.store)
        #expect(dot.schedule("Stand up", at: date.addingTimeInterval(30), cadence: .once,
                             options: .init(tool: .github), reminder: true))
        #expect(dot.jobs.first?.options.active == false)
        dot.stop()
        date.addTimeInterval(3600)
        dot.start(assistant: f.store)
        dot.start(assistant: f.store)
        dot.tick()
        #expect(dot.jobs.first?.paused == true && dot.unread == 1)
        #expect(dot.messages.map(\.content) == ["Stand up"])
        #expect(f.apple.requests.isEmpty && f.groq.requests.isEmpty)
        dot.stop()
        dot.start(assistant: f.store)
        #expect(dot.unread == 1)
    }

    @Test func catchesUpOnceAndKeepsProvidersSeparate() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try await f.connect()
        var date = Date.now
        let dot = DotStore(vault: f.vault, now: { date })
        dot.start(assistant: f.store)
        #expect(dot.schedule("scheduled", at: date.addingTimeInterval(300), cadence: .hourly))
        let job = try #require(dot.jobs.first)
        dot.setPaused(true)
        dot.stop()
        date.addTimeInterval(24 * 3600)
        dot.start(assistant: f.store)
        dot.tick()
        #expect(f.groq.requests.isEmpty && dot.paused)
        dot.setPaused(false)
        dot.tick()
        dot.tick()
        try await f.wait { !dot.isRunning }
        #expect(f.groq.requests.count == 1 && dot.messages.count == 1)
        let next = try #require(dot.jobs.first?.nextRun)
        #expect(next > date && next < date.addingTimeInterval(3600))
        try await f.connect()
        date = next
        dot.tick()
        #expect(dot.jobs.first?.paused == true && dot.jobs.first?.lastError != nil)
        #expect(f.groq.requests.count == 1)
        dot.deleteJob(job.id)
        #expect(dot.jobs.isEmpty)
    }

    @Test func manualRunsPauseCancellationAndDeadlineIgnoreLateUpdates() async throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        f.apple.time = .seconds(3)
        let dot = DotStore(vault: f.vault, timeout: .milliseconds(150))
        dot.start(assistant: f.store)
        #expect(dot.schedule("prompt", at: Date().addingTimeInterval(500), cadence: .daily))
        let job = try #require(dot.jobs.first)
        dot.runNow(job.id)
        try await f.wait { dot.messages.last?.content == "Partial" }
        #expect(!dot.send("another"))
        dot.toggleJob(job.id)
        #expect(!dot.isRunning && dot.jobs.first?.paused == true)
        try await f.wait { f.overlap.cancelled == 1 }
        #expect(dot.messages.isEmpty)
        dot.runNow(job.id)
        try await f.wait { !dot.isRunning }
        #expect(dot.jobs.first?.lastError?.contains("Time limit") == true)
        #expect(dot.jobs.first?.nextRun == job.nextRun && dot.messages.isEmpty)
        dot.runNow(job.id)
        dot.cancel()
        #expect(dot.jobs.first?.lastError == "Stopped")
    }

    @Test func dailyAndWeeklyRespectLocalTimeAcrossDaylightSavings() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let friday = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 2, hour: 9, minute: 30)))
        let sunday = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 4, hour: 8)))
        let expected = try #require(calendar.date(from: .init(year: 2026, month: 10, day: 4, hour: 9, minute: 30)))
        #expect(DotCadence.daily.next(after: sunday, anchor: friday, calendar: calendar) == expected)
        #expect(DotCadence.weekly.next(after: sunday, anchor: friday, calendar: calendar) == calendar.date(byAdding: .day, value: 7, to: friday))
    }

    @Test func timeHintsShowLocalDatesAndCadencesForReview() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let base = try #require(calendar.date(from: .init(year: 2026, month: 12, day: 14, hour: 10, minute: 23)))
        let examples: [(String, Bool, DotCadence, Int, Int, Int)] = [
            ("Remind me in 15 minutes to stretch", true, .once, 14, 10, 38),
            ("Remind me tomorrow at 12 am", true, .once, 15, 0, 0),
            ("Schedule a report every day at 8:45am", false, .daily, 15, 8, 45),
            ("Refresh every evening", false, .daily, 14, 18, 0),
            ("Remind me weekly at 12:05 PM", true, .weekly, 14, 12, 5),
            ("Check every hour", false, .hourly, 14, 11, 23),
            ("Check at 19:00", false, .once, 14, 19, 0),
            ("Review every weekday", false, .once, 14, 11, 23)
        ]
        for (text, reminder, cadence, day, hour, minute) in examples {
            let hint = DotScheduleSuggestion(text, now: base, calendar: calendar)
            #expect(hint.reminder == reminder)
            #expect(hint.cadence == cadence)
            #expect(hint.date == calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }
    }
}
