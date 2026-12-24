import Foundation
import Testing
@testable import Atlas

@MainActor @Suite("Focus timer")
struct FocusTimerTests {
    @Test func missedTicksAndFractionalPause() {
        var time = 100.0
        var rings = 0
        let timer = AtlasFocusTimer(now: { time }, ring: { rings += 1 })
        timer.setMinutes(1)
        timer.start()
        time += 30.75
        timer.pause()
        #expect(timer.isPaused && timer.display == "00:30")
        time += 1000
        timer.refresh()
        #expect(timer.remaining == 30)
        timer.start()
        time += 29.25
        timer.refresh()
        timer.refresh()
        #expect(timer.didFinish && timer.display == "00:00")
        #expect(rings == 1 && timer.completed == 1)
        timer.reset()
        #expect(!timer.isRunning && !timer.didFinish && timer.display == "01:00")
    }

    @Test func boundsAndSessionIsolation() {
        let timer = AtlasFocusTimer(now: { 0 }, ring: {})
        timer.setMinutes(90)
        #expect(timer.minutes == 60)
        timer.select(.short)
        #expect(timer.display == "05:00")
        timer.setMinutes(0)
        timer.start()
        timer.setMinutes(17)
        timer.select(.long)
        #expect(timer.mode == .short && timer.display == "01:00")
        timer.reset()
        timer.select(.focus)
        #expect(timer.minutes == 60)
    }

    @Test func breaksAndMutedCompletion() {
        var time = 0.0
        var rings = 0
        let timer = AtlasFocusTimer(now: { time }, ring: { rings += 1 })
        timer.chimeEnabled = false
        for i in 1...4 {
            timer.start()
            time += 4000
            timer.refresh()
            #expect(timer.completed == i)
            #expect(timer.next == (i == 4 ? .long : .short))
            timer.select(timer.next)
            timer.start()
            time += 3600
            timer.pause()
            #expect(timer.didFinish && timer.completed == i && timer.next == .focus)
            timer.select(timer.next)
        }
        #expect(rings == 0)
    }
}
