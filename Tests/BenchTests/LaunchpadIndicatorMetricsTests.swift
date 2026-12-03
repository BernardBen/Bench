import Foundation
import Testing
@testable import Bench

struct LaunchpadIndicatorMetricsTests {
    @Test func widthMatchesEveryDotWithoutChangingThreePageBaseline() {
        #expect(LaunchpadIndicatorMetrics(pageCount: 3).width == 48)
        #expect(LaunchpadIndicatorMetrics(pageCount: 4).width == 61)
        #expect(LaunchpadIndicatorMetrics(pageCount: 5).width == 74)
        #expect(LaunchpadIndicatorMetrics(pageCount: 0).width == 22)
    }

    @Test func onlyAdjacentJumpsSlideAcrossCachedPages() {
        #expect(LaunchpadPageTransition.slides(from: 0, to: 1))
        #expect(LaunchpadPageTransition.slides(from: 4, to: 3))
        #expect(!LaunchpadPageTransition.slides(from: 0, to: 4))
        #expect(!LaunchpadPageTransition.slides(from: 4, to: 0))
        #expect(!LaunchpadPageTransition.slides(from: 0, to: 0))
        #expect(!LaunchpadPageTransition.slides(from: -1, to: 0))
    }

    @Test func indicatorScrollBelongsToPagerButItsButtonsAndOtherWindowsStayNative() {
        #expect(LaunchpadWindowInputScope.accepts(isMain: true, isIndicator: false, isScroll: true))
        #expect(LaunchpadWindowInputScope.accepts(isMain: true, isIndicator: false, isScroll: false))
        #expect(LaunchpadWindowInputScope.accepts(isMain: false, isIndicator: true, isScroll: true))
        #expect(!LaunchpadWindowInputScope.accepts(isMain: false, isIndicator: true, isScroll: false))
        #expect(!LaunchpadWindowInputScope.accepts(isMain: false, isIndicator: false, isScroll: true))
        #expect(!LaunchpadWindowInputScope.accepts(isMain: false, isIndicator: false, isScroll: false))
    }

    @Test func resizingRemainsCenteredOnScreenWithNonzeroOrigin() {
        let screen = CGRect(x: -1920, y: 400, width: 1920, height: 1080)
        for count in 1...10 {
            let metrics = LaunchpadIndicatorMetrics(pageCount: count)
            let frame = metrics.frame(in: screen)
            #expect(frame.midX == screen.midX)
            #expect(frame.minY == screen.minY + 75)
            #expect(frame.height == 18)
        }
    }
}
