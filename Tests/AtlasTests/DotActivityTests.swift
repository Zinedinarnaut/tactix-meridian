import SwiftUI
import Testing
@testable import Atlas

@Suite("Dot activity")
struct DotActivityTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func localJob(_ time: Date) -> DotJob {
        DotJob(prompt: "Mac reminder", provider: .apple, credentialID: nil, at: time,
               cadence: .once, options: .init(), reminder: true)
    }

    @Test func resultsAreFoldedIntoTheirPiTaskRegardlessOfArrivalOrder() {
        let mac = localJob(now)
        let watch = DotCloudJob(id: mac.id, kind: .github, prompt: "Swift releases", keywords: "swift",
                                cadence: .daily, nextRun: now, paused: false, lastRun: nil, lastError: nil, summarize: nil)
        let latest = DotCloudOutput(id: UUID(), jobID: watch.id, prompt: watch.prompt, text: "New version",
                                    createdAt: now.addingTimeInterval(-120), sources: [])
        let older = DotCloudOutput(id: UUID(), jobID: watch.id, prompt: watch.prompt, text: "No changes",
                                   createdAt: now.addingTimeInterval(-86400), sources: [])
        let archived = DotCloudOutput(id: UUID(), jobID: UUID(), prompt: "Reminder", text: "Finished",
                                      createdAt: now, sources: [])
        let feed = DotActivityItem.items(mac: [mac], pi: [watch], outputs: [latest, archived, older])
        #expect(feed.count == 3)
        #expect(Set(feed.map(\.id)) == [.mac(mac.id), .pi(watch.id), .result(archived.id)])
        #expect(feed.first { $0.id == .pi(watch.id) }?.date == latest.createdAt)
    }

    @Test func groupsByLocalCalendarDayAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 12)))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let later = tomorrow.addingTimeInterval(300)
        let mac = [yesterday, later, today, tomorrow].map(localJob)
        let feed = DotActivityItem.items(mac: mac, pi: [], outputs: [])
        let days = DotActivityItem.days(feed, now: today, calendar: calendar)
        #expect(days.map(\.label) == ["Today", "Tomorrow", "Yesterday"])
        #expect(days.flatMap { $0.items.map(\.date) } == [today, tomorrow, later, yesterday])
    }

    @Test func messageSearchIncludesArchivedPiResultsAndDropsThemOnSignOut() {
        let message = AssistantMessage(role: .assistant, content: "A new Swift package", createdAt: now)
        let update = DotCloudOutput(id: UUID(), jobID: UUID(), prompt: "Swift releases", text: "No changes",
                                    createdAt: now.addingTimeInterval(-3600), sources: [])
        let incomplete = AssistantMessage(role: .assistant, content: "")
        let matches = DotActivityItem.search([incomplete, message], outputs: [update], query: "  SWIFT  ")
        #expect(matches.map(\.id) == [message.id, update.id])
        #expect(DotActivityItem.search([incomplete, message], outputs: [], query: "").map(\.id) == [message.id])
    }

    @MainActor @Test func macResultLinksByTaskIDAndFollowsClearingHistory() throws {
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); f.clean() }
        for _ in 0..<2 {
            try #require(dot.schedule("Same title", at: Date().addingTimeInterval(3600), cadence: .once, reminder: true))
        }
        let first = try #require(dot.jobs.first?.id)
        let second = try #require(dot.jobs.last?.id)
        dot.runNow(first)
        let message = try #require(dot.lastResult(for: first))
        #expect(dot.lastResult(for: second) == nil)
        dot.runNow(second)
        #expect(dot.lastResult(for: first)?.id == message.id)
        let other = try #require(dot.lastResult(for: second))
        #expect(other.id != message.id)
        dot.clearChat()
        #expect(dot.jobs.count == 2 && dot.lastResult(for: first) == nil && dot.lastResult(for: second) == nil)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"] != nil))
    func renderActivity() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["ATLAS_DOT_PREVIEW"])
        let f = try WorkspaceFixture()
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        let today = try #require(Calendar.current.date(bySettingHour: 8, minute: 24, second: 0, of: Date()))
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        let watch = DotCloudJob(id: UUID(), kind: .github, prompt: "Morning brief", keywords: "swiftlang/swift",
                                cadence: .daily, nextRun: tomorrow, paused: false, lastRun: min(today, .now),
                                lastError: nil, summarize: true)
        let result = DotCloudOutput(id: UUID(), jobID: watch.id, prompt: watch.prompt,
                                    text: "Shared the latest changes in Swift.", createdAt: min(today, .now), sources: [])
        let endpoint = try CTOSAccountEndpoint(url: #require(URL(string: "https://pi.fixture.test")))
        let account = CTOSAccountStore(endpoint: endpoint, vault: f.vault, apiFactory: { _ in CloudAccountAPI() })
        let cloud = DotCloudStore(account: account, vault: f.vault) { _, _, _ in
            DotCloudState(jobs: [watch], outputs: [result])
        }
        defer { cloud.stop(); dot.stop(); f.clean() }
        await account.signIn(username: "fixture", password: "fixture")
        cloud.start()
        cloud.setEnabled(true)
        try await f.wait { !cloud.busy && cloud.jobs.count == 1 }
        try #require(dot.schedule("Check the build", at: tomorrow, cadence: .once, reminder: true))
        let view = NSHostingView(rootView: DotActivity(dot: dot, draft: DotDraft(), cloud: cloud))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(180))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dot-activity.png"))
    }
}
