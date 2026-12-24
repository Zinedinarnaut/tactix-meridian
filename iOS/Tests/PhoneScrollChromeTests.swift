import Foundation
import Testing
#if canImport(CTOSBrowser)
@testable import CTOSBrowser
#else
@testable import PhoneCoreHarness
#endif

@Suite("Scroll-aware phone toolbar")
struct PhoneScrollChromeTests {
    @Test func sustainedDownwardReadingHidesOnceAfterHysteresis() {
        var state = PhoneScrollChromeState()
        for y: CGFloat in [100, 108, 116, 120, 130, 147] {
            #expect(state.update(sample(y: y)) == nil)
            #expect(!state.isHidden)
        }
        #expect(state.update(sample(y: 148)) == true)
        #expect(state.isHidden)
        for y: CGFloat in [160, 180, 220] { #expect(state.update(sample(y: y)) == nil) }
    }

    @Test func smallJitterDoesNotHideOrRevealControls() {
        var visible = PhoneScrollChromeState()
        for _ in 0..<10 {
            for y: CGFloat in [120, 121, 120, 123, 121, 122, 120] { #expect(visible.update(sample(y: y)) == nil) }
        }
        #expect(!visible.isHidden)
        var hidden = hiddenState()
        for _ in 0..<10 {
            for y: CGFloat in [149, 148, 147, 148, 146, 148] { #expect(hidden.update(sample(y: y)) == nil) }
        }
        #expect(hidden.isHidden)
    }

    @Test func upwardReadingRevealsEarlierAndAReversalDoesNotImmediatelyHideAgain() {
        var state = hiddenState()
        #expect(state.update(sample(y: 200)) == nil)
        #expect(state.update(sample(y: 195)) == nil)
        #expect(state.update(sample(y: 185)) == nil)
        #expect(state.isHidden)
        #expect(state.update(sample(y: 184)) == false)
        #expect(!state.isHidden)
        for y: CGFloat in [187, 200] { #expect(state.update(sample(y: y)) == nil) }
        #expect(state.update(sample(y: 232)) == true)
    }

    @Test func reversingDirectionDiscardsTravelFromTheOldDirection() {
        var state = PhoneScrollChromeState()
        for y: CGFloat in [100, 140, 135, 155, 182] { #expect(state.update(sample(y: y)) == nil) }
        #expect(state.update(sample(y: 183)) == true)
        for y: CGFloat in [177, 181, 170] { #expect(state.update(sample(y: y)) == nil) }
        #expect(state.update(sample(y: 165)) == false)
    }

    @Test func newGestureUsesAFreshBaselineAndKeepsTheCurrentVisibility() {
        var state = PhoneScrollChromeState()
        #expect(state.update(sample(y: 100)) == nil)
        #expect(state.update(sample(y: 140)) == nil)
        state.beginGesture()
        #expect(state.update(sample(y: 200)) == nil)
        #expect(state.update(sample(y: 207)) == nil)
        #expect(state.update(sample(y: 248)) == true)
        state.beginGesture()
        #expect(state.isHidden)
        #expect(state.update(sample(y: 400)) == nil)
        #expect(state.update(sample(y: 385)) == nil)
        #expect(state.update(sample(y: 384)) == false)
    }

    @Test func bottomRubberBandReturnIsNotAnUpwardReadingGesture() {
        var state = hiddenState()
        #expect(state.update(sample(y: 1_650)) == nil)
        // The valid maximum is 1,700. Both overscroll samples must discard their travel.
        for y: CGFloat in [1_740, 1_710, 1_700, 1_695] { #expect(state.update(sample(y: y)) == nil) }
        #expect(state.isHidden)
        state.beginGesture()
        #expect(state.update(sample(y: 1_695)) == nil)
        #expect(state.update(sample(y: 1_679)) == false)
    }

    @Test func topPullRefreshZoomAndShortPagesRevealControls() {
        for forced in [sample(y: 12), sample(y: -60), sample(y: 300, refreshing: true),
                       sample(y: 300, zooming: true), sample(y: 100, contentHeight: 740)] {
            var state = hiddenState()
            #expect(state.update(forced) == false)
            #expect(!state.isHidden)
        }
        var shortPage = PhoneScrollChromeState()
        for y: CGFloat in [-30, 0, 30, 70, 100, 60, 0] {
            #expect(shortPage.update(sample(y: y, contentHeight: 700)) == nil)
            #expect(!shortPage.isHidden)
        }
    }

    @Test func topProtectedRegionDoesNotHideAtTheTravelThreshold() {
        var state = PhoneScrollChromeState()
        #expect(state.update(sample(y: 24)) == nil)
        #expect(state.update(sample(y: 72)) == nil)
        #expect(!state.isHidden)
        #expect(state.update(sample(y: 73)) == true)
    }

    @Test func toolbarViewportChangesInsetsAndPageGrowthDoNotCreateReversals() {
        for changed in [sample(y: 84, viewportHeight: 756), sample(y: 104, topInset: 44),
                        sample(y: 148, bottomInset: 56), sample(y: 92, contentHeight: 2_700)] {
            var state = hiddenState()
            #expect(state.update(changed) == nil)
            #expect(state.isHidden)
            var moving = changed; moving.offsetY -= 15
            #expect(state.update(moving) == nil)
            moving.offsetY -= 1
            #expect(state.update(moving) == false)
        }
    }

    @Test func programmaticRestoreAndKeyboardOffsetsDoNotChangeVisibility() {
        var state = PhoneScrollChromeState()
        for y: CGFloat in [0, 500, 900] { #expect(state.update(sample(y: y, user: false)) == nil) }
        #expect(!state.isHidden)
        state.beginGesture()
        #expect(state.update(sample(y: 900)) == nil)
        #expect(state.update(sample(y: 947)) == nil)
        #expect(state.update(sample(y: 948)) == true)
        for y: CGFloat in [600, 550] { #expect(state.update(sample(y: y, user: false)) == nil) }
        #expect(state.isHidden)
        state.beginGesture()
        #expect(state.update(sample(y: 550)) == nil)
        #expect(state.update(sample(y: 535)) == nil)
        #expect(state.update(sample(y: 534)) == false)
    }

    @Test func resetForANewTabPrivacySpaceOrNavigationAlwaysStartsVisible() {
        var state = hiddenState()
        state.reset()
        #expect(!state.isHidden)
        #expect(state.update(sample(y: 400)) == nil)
        #expect(state.update(sample(y: 447)) == nil)
        #expect(state.update(sample(y: 448)) == true)
    }

    @Test func invalidGeometryRevealsAndDiscardsTheOldMovementBaseline() {
        for invalid in [sample(y: .nan), sample(y: .infinity), sample(y: 300, contentHeight: .infinity),
                        sample(y: 300, viewportHeight: 0), sample(y: 300, topInset: .nan),
                        sample(y: 300, bottomInset: .infinity)] {
            var state = hiddenState()
            #expect(state.update(invalid) == false)
            #expect(!state.isHidden)
            #expect(state.update(sample(y: 500)) == nil)
            #expect(state.update(sample(y: 547)) == nil)
            #expect(state.update(sample(y: 548)) == true)
        }
    }

    private func hiddenState() -> PhoneScrollChromeState {
        var state = PhoneScrollChromeState()
        #expect(state.update(sample(y: 100)) == nil)
        #expect(state.update(sample(y: 148)) == true)
        return state
    }
    private func sample(y: CGFloat, contentHeight: CGFloat = 2_400, viewportHeight: CGFloat = 700,
                        topInset: CGFloat = 0, bottomInset: CGFloat = 0, user: Bool = true,
                        refreshing: Bool = false, zooming: Bool = false) -> PhoneScrollChromeState.Sample {
        .init(offsetY: y, contentHeight: contentHeight, viewportHeight: viewportHeight,
              topInset: topInset, bottomInset: bottomInset, isUserScrolling: user,
              isRefreshing: refreshing, isZooming: zooming)
    }
}
