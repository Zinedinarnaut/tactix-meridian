import AppKit
import Testing
@testable import Atlas

@MainActor @Suite("Island and seasonal appearance")
struct IslandAndSeasonTests {
    @Test func windowPlacementAccountsForCameraAndOffsetDisplays() {
        let screen = CGRect(x: -1512, y: 140, width: 1512, height: 982)
        let anchor = CGRect(x: -190, y: 807, width: 114, height: 44)
        let camera = IslandGeometry(cameraWidth: 192, topHeight: 38)
        for activity in [IslandActivity.focus, .idle, .download, .assistant] {
            let small = camera.frame(open: false, activity: activity, screen: screen, anchor: anchor)
            #expect(small.width > 192 && small.height == 38)
            #expect(small.midX == screen.midX && small.maxY == screen.maxY)
            let big = camera.frame(open: true, activity: activity, screen: screen, anchor: anchor)
            #expect(big.maxY == small.maxY && big.midX == small.midX)
            #expect(big.width >= IslandGeometry.bodyWidth && big.height > IslandGeometry.bodyHeight)
            let floating = IslandGeometry.window.frame(open: true, activity: activity, screen: screen, anchor: anchor)
            #expect(screen.contains(floating) && floating.maxY == anchor.maxY)
            let compact = IslandGeometry.window.frame(open: false, activity: activity, screen: screen, anchor: anchor)
            #expect(anchor.contains(compact))
        }
    }

    @Test func activityPriorityAndHoverCancellation() async {
        #expect(IslandActivity.select(timer: true, downloading: true, generating: true) == .focus)
        #expect(IslandActivity.select(timer: false, downloading: true, generating: true) == .download)
        #expect(IslandActivity.select(timer: false, downloading: false, generating: true) == .assistant)
        #expect(IslandActivity.select(timer: false, downloading: false, generating: false) == .idle)
        let state = IslandPresentation()
        state.hoverDelay = 10
        state.pointer(true)
        state.pointer(false)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!state.expanded)
        state.activity = .focus
        state.open()
        #expect(state.expanded && state.section == .timer)
        state.open(.tools)
        #expect(state.section == .tools)
        state.detach()
        #expect(!state.expanded)
        state.hoverDelay = nil
        state.pointer(true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!state.expanded)
    }

    @Test func themesFollowLocalCalendarAndRecurEveryYear() throws {
        let zone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let format = ISO8601DateFormatter()
        func season(_ utc: String, enabled: Bool = true) throws -> AtlasSeason? {
            AtlasSeason.active(on: try #require(format.date(from: utc)), enabled: enabled, timeZone: zone)
        }
        #expect(try season("2026-09-30T13:59:59Z") == nil)
        #expect(try season("2026-09-30T14:00:00Z") == .halloween)
        #expect(try season("2026-10-31T13:00:00Z") == nil)
        #expect(try season("2026-11-30T13:00:00Z") == .christmas)
        #expect(try season("2026-12-31T13:00:00Z") == nil)
        #expect(try season("2027-12-24T21:00:00Z") == .christmas)
        #expect(try season("2027-12-24T21:00:00Z", enabled: false) == nil)
        #expect(try season("2028-10-08T12:00:00Z", enabled: false) == nil)
    }

    @Test func unifiedWorkspaceHasDistinctDestinationsAndRespectsPrivacy() {
        let items = DeskAction.create + DeskAction.intelligence + DeskAction.tools
        #expect(Set(items).count == items.count)
        #expect(Set(items.compactMap(\.researchSection)) == Set(WorkspaceSection.allCases).subtracting([.research]))
        #expect(DeskAction.intelligence.contains(.dot))
        #expect(DeskAction.notebook.page == .notebook && DeskAction.answers.researchSection == .notebook)
        #expect(!DeskAction.workspace.supported(isPrivate: true, website: true))
        #expect(!DeskAction.clip.supported(isPrivate: false, website: false))
        #expect((DeskAction.create + DeskAction.intelligence).allSatisfy { !$0.supported(isPrivate: true, website: true) })
        #expect(PaletteSearch.commands("desk tools", isPrivate: false, website: false).first == .workspace)
    }
}
