import Foundation
import Testing
@testable import Atlas

@MainActor
@Suite("Tab order and resource planning", .serialized)
struct TabCoreTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func strip(_ count: Int) -> [BrowserTab] {
        (0..<count).map { i in
            let tab = BrowserTab(url: "https://fixture.test/\(i)", title: "Tab \(i)",
                                 isPinned: i < count / 8 || i == count - 2,
                                 lastActiveAt: now.addingTimeInterval(i % 3 == 0 ? -300 : -1200))
            tab.isSleeping = i % 7 == 0
            return tab
        }
    }

    @Test func stablePinGroupsRetainEveryOriginalObject() {
        let tabs = strip(7)
        tabs[3].internalPage = .settings
        let selected = tabs[5]
        for mask in 0..<(1 << tabs.count) {
            for (i, tab) in tabs.enumerated() { tab.isPinned = mask & (1 << i) != 0 }
            let result = AtlasTabPlan.pinnedFirst(tabs)
            let expected = tabs.sorted { $0.isPinned && !$1.isPinned }
            #expect(result.elementsEqual(expected, by: { $0 === $1 }))
            #expect(result.contains { $0 === selected })
        }
        #expect(AtlasTabPlan.pinnedFirst([]).isEmpty)
        #expect(AtlasTabPlan.pinnedFirst([selected]).first === selected)
    }

    @Test func onlyAwakeIdleTabsReachTheExistingEligibilityChecks() {
        let tabs = strip(7)
        for (i, seconds) in [900.0, 899.999, 900, 901, -1, 900, 1200].enumerated() {
            tabs[i].lastActiveAt = now.addingTimeInterval(-seconds)
        }
        tabs[6].isSleeping = true
        let candidates = AtlasTabPlan.inactive(tabs, now: now, interval: 900)
        #expect(candidates.map(\.id) == [tabs[2].id, tabs[3].id, tabs[5].id])
        #expect(AtlasTabPlan.inactive([], now: now, interval: 900).isEmpty)
        #expect(AtlasTabPlan.inactive(tabs, now: now, interval: .nan).isEmpty)
        #expect(AtlasTabPlan.inactive(tabs, now: now, interval: 0).isEmpty)
    }

    @Test func inspectionHintsSurviveReorderingAndNeverSelectAReplacement() throws {
        var tabs = strip(8)
        let candidate = try #require(AtlasTabPlan.inactive(tabs, now: now, interval: 900).first)
        let original = tabs[1]
        #expect(candidate.resolve(in: tabs) === original)
        tabs.swapAt(1, 6)
        #expect(candidate.resolve(in: tabs) === original)
        tabs.remove(at: 6)
        #expect(candidate.resolve(in: tabs) == nil)
        #expect(candidate.resolve(in: []) == nil)
    }

    #if ATLAS_RUST_DOT
    /// One pass includes reading the actual observable tab properties, building
    /// the plan and resolving each proposed tab once. All paths get an identical
    /// clock and timeout, excluding UserDefaults and renderer inspection.
    private func originalScan(_ tabs: [BrowserTab]) -> [UUID] {
        let candidates = tabs.filter { !$0.isSleeping && now.timeIntervalSince($0.lastActiveAt) >= 900 }.map(\.id)
        return candidates.compactMap { id in tabs.first { $0.id == id }?.id }
    }

    private func swiftWithSlots(_ tabs: [BrowserTab]) -> [UUID] {
        let plan = tabs.indices.compactMap { slot -> AtlasTabPlan.Candidate? in
            let tab = tabs[slot]
            guard !tab.isSleeping, tab.lastActiveAt.timeIntervalSinceReferenceDate.isFinite,
                  now.timeIntervalSince(tab.lastActiveAt) >= 900 else { return nil }
            return .init(id: tab.id, slot: slot)
        }
        return plan.compactMap { $0.resolve(in: tabs)?.id }
    }

    private func rustWithSlots(_ tabs: [BrowserTab]) -> [UUID] {
        AtlasTabPlan.inactive(tabs, now: now, interval: 900).compactMap { $0.resolve(in: tabs)?.id }
    }

    @Test func plannersAgreeAcrossStripSizes() {
        for n in [0, 1, 8, 99, 512] {
            let tabs = strip(n)
            #expect(originalScan(tabs) == rustWithSlots(tabs))
            #expect(swiftWithSlots(tabs) == rustWithSlots(tabs))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CORE_BENCHMARK"] == "1"))
    func tabPlanningBenchmark() {
        for n in [8, 512] {
            let tabs = strip(n)
            let paths: [(String, () -> [UUID])] = [
                ("pinSwift", { tabs.sorted { $0.isPinned && !$1.isPinned }.map(\.id) }),
                ("pinRust", { AtlasTabPlan.pinnedFirst(tabs).map(\.id) }),
                ("idleSwift", { originalScan(tabs) }),
                ("idleSwiftSlots", { swiftWithSlots(tabs) }),
                ("idleRustSlots", { rustWithSlots(tabs) })
            ]
            let expectedPin = paths[0].1(), expectedScan = paths[2].1()
            let iterations = n == 8 ? 256 : 8
            var samples = Array(repeating: [Double](), count: paths.count)
            for round in 0..<25 {
                // Rotate first position. The first full cycle warms caches.
                for start in paths.indices {
                    let index = (start + round) % paths.count
                    let run = paths[index].1
                    let expected = index < 2 ? expectedPin : expectedScan
                    var last = [UUID]()
                    var count = 0
                    let clock = ContinuousClock.now
                    for _ in 0..<iterations {
                        last = run()
                        count += last.count
                    }
                    let elapsed = clock.duration(to: .now).components
                    precondition(last == expected && count == iterations * expected.count)
                    let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                    if round >= paths.count { samples[index].append(ms / Double(iterations)) }
                }
            }
            for i in paths.indices {
                let measured = samples[i].sorted(), middle = measured.count / 2
                let median = (measured[middle - 1] + measured[middle]) / 2
                print("TabCore \(paths[i].0) tabs=\(n) medianMs=\(median) samples=\(measured.count) batch=\(iterations)")
            }
        }
    }
    #endif
}
