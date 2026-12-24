import SwiftUI
import Testing
@testable import Atlas

@MainActor @Suite("Dot profiles, presence and home routing", .serialized)
struct DotExperienceTests {
    @Test func setupAndMailboxAreEncryptedAndScoped() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let dot = DotStore(vault: f.vault)
        defer { dot.stop() }
        dot.start(assistant: f.store)
        #expect(dot.needsSetup && dot.name == "Dot" && dot.avatarID == "cloud")
        #expect(!dot.configure(name: " ", face: .owl, hue: 0.6))
        #expect(!dot.configure(name: "Olive", face: .custom, hue: 0.6))
        #expect(!dot.configure(name: "Olive", face: .owl, hue: .infinity))
        #expect(dot.needsSetup)
        #expect(dot.configure(name: "Olive", face: .owl, hue: 0.36))
        dot.setResponseMode(.fast)
        #expect(dot.setMailbox(" Olive+dot@Example.ORG "))
        for bad in ["", "a@host", "me@dotmail.com", "me@dotemail.com", "a@@host.net",
                    "a@b.net\nBcc: x@example.org", "name@example.org,other@example.com", "a..b@example.com"] {
            #expect(!dot.setMailbox(bad))
        }
        dot.stop()
        let bytes = try Data(contentsOf: f.vault.recordURL(for: "dot-plan"))
        #expect(bytes.range(of: Data("olive+dot".utf8)) == nil)
        dot.start(assistant: f.store)
        #expect(!dot.needsSetup && dot.name == "Olive" && dot.avatarID == "owl")
        #expect(dot.accentHue == 0.36 && dot.responseMode == .fast)
        #expect(dot.mailbox == "olive+dot@example.org")
        #expect(dot.setMailbox(nil))
        #expect(dot.mailbox == nil)
    }

    @Test func preservesPreviousProfileWithoutAnotherSetup() throws {
        struct LegacyPlan: Codable {
            var name = "Existing"
            var paused = true
            var memories: [DotMemory] = []
            var jobs: [DotJob] = []
        }
        let f = try WorkspaceFixture()
        defer { f.clean() }
        try f.vault.write(LegacyPlan(), key: "dot-plan")
        let dot = DotStore(vault: f.vault)
        defer { dot.stop() }
        dot.start(assistant: f.store)
        #expect(!dot.needsSetup && dot.name == "Existing" && dot.paused)
        #expect(dot.avatarID == "clare" && dot.accentHue == 0.943 && dot.responseMode == .adaptive)
    }

    @Test func activeExpiresAndNeverOverridesUnavailable() {
        let t = Date()
        #expect(DotPresence(available: true, paused: false, busy: false, last: t, now: t) == .active)
        #expect(DotPresence(available: true, paused: false, busy: false, last: t, now: t.addingTimeInterval(90)) == .away(t))
        #expect(DotPresence(available: false, paused: true, busy: true, last: t, now: t) == .offline)
        #expect(DotPresence(available: true, paused: true, busy: true, last: t, now: t) == .paused)
        #expect(DotPresence(available: true, paused: false, busy: true, last: nil, now: t) == .working)
    }

    @Test func modesAndDragBounds() {
        #expect(DotResponseMode.adaptive.effort(for: "compare these two", setting: .low, voice: false) == .high)
        #expect(DotResponseMode.adaptive.effort(for: "hi", setting: .low, voice: false) == .medium)
        #expect(DotResponseMode.deep.effort(for: "hi", setting: .high, voice: true) == .low)
        #expect(DotResponseMode.fast.effort(for: "hi", setting: .high, voice: false) == .low)
        #expect(DotSplit.width(available: 1080, requested: 1400, expanded: false) == 768)
        #expect(DotSplit.width(available: 1080, requested: -50, expanded: false) == 352)
        #expect(DotSplit.width(available: 1080, requested: 623, expanded: true) == 623)
    }

    @Test func homeRequestsPreserveDraftAndStayOutOfPrivateWindows() throws {
        let f = try WorkspaceFixture()
        defer { f.clean() }
        let library = LibraryStore(directory: f.temp, vault: f.vault)
        let store = BrowserStore(restoreSession: false, library: library)
        let other = BrowserStore(isPrivate: true, library: library)
        let dot = DotStore(vault: f.vault)
        dot.start(assistant: f.store)
        defer { dot.stop(); store.closeWindow(); other.closeWindow() }
        store.dot = dot
        other.dot = dot
        #expect(!other.askDot("private"))
        #expect(other.dotDraft.text.isEmpty)
        #expect(dot.configure(name: "Buddy", face: .heart, hue: 0.34))
        #expect(store.askDot("first"))
        #expect(store.selectedTab.internalPage == .dot && store.dotDraft.pendingHomeMessage != nil)
        #expect(!store.askDot("second"))
        #expect(store.dotDraft.text == "first")
        store.runDesk(.ask)
        #expect(store.selectedTab.internalPage == .dot && !store.showAssistant)
        store.closeTab(store.selection)
        #expect(store.askDot("draft", submit: false))
        #expect(store.dotDraft.pendingHomeMessage == nil && store.dotDraft.text == "draft")
    }
}
