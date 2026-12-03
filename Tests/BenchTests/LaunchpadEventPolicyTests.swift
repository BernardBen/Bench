import Foundation
import Testing
@testable import Bench

struct LaunchpadEventPolicyTests {
    private static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private static let search = CGRect(x: 250, y: 30, width: 300, height: 44)
    private static let icon = CGRect(x: 100, y: 150, width: 80, height: 100)
    private static let blank = CGPoint(x: 700, y: 500)

    private struct Fixture {
        var policy = LaunchpadEventPolicy()
        let windowNumber = 41
        var session = UUID()

        init() {
            policy.begin(windowNumber: windowNumber, session: session, now: 0)
            policy.updateHitFrames([LaunchpadEventPolicyTests.search, LaunchpadEventPolicyTests.icon])
        }

        mutating func decide(
            _ kind: LaunchpadInputKind,
            windowNumber: Int? = nil,
            session: UUID? = nil,
            point: CGPoint = LaunchpadEventPolicyTests.blank,
            bounds: CGRect = LaunchpadEventPolicyTests.bounds,
            isFlipped: Bool = true,
            now: TimeInterval = 1
        ) -> LaunchpadInputDecision {
            policy.decide(
                kind: kind,
                windowNumber: windowNumber ?? self.windowNumber,
                session: session ?? self.session,
                pointInContent: point,
                contentBounds: bounds,
                isFlipped: isFlipped,
                now: now
            )
        }
    }

    @Test func otherWindowEscapePassesThrough() {
        var fixture = Fixture()
        #expect(fixture.decide(.keyDown(keyCode: 53), windowNumber: 42) == .passThrough)
    }

    @Test func otherWindowMouseDownPassesThroughDespiteBlankCoordinates() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown, windowNumber: 42) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func otherWindowMouseUpDoesNotConsumeOrClearPendingRelease() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        #expect(fixture.decide(.leftMouseUp, windowNumber: 42) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .consume)
    }

    @Test func otherWindowScrollPassesThrough() {
        var fixture = Fixture()
        #expect(fixture.decide(.scroll, windowNumber: 42) == .passThrough)
    }

    @Test func oldSessionCannotHandleEventsOrClearPendingRelease() {
        var fixture = Fixture()
        let oldSession = UUID()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        for kind in [LaunchpadInputKind.keyDown(keyCode: 53), .leftMouseDown, .leftMouseUp, .scroll] {
            #expect(fixture.decide(kind, session: oldSession) == .passThrough)
        }
        #expect(fixture.decide(.leftMouseUp) == .consume)
    }

    @Test func missingWindowCannotHandleAnyInput() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        for kind in [LaunchpadInputKind.keyDown(keyCode: 53), .leftMouseDown, .leftMouseUp, .scroll] {
            #expect(fixture.decide(kind, windowNumber: -1) == .passThrough)
        }
        #expect(fixture.decide(.leftMouseUp) == .consume)
    }

    @Test func closeAndReopenResetPendingReleaseAndGeometry() {
        var fixture = Fixture()
        let oldSession = fixture.session
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        fixture.policy.end()
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
        #expect(fixture.decide(.keyDown(keyCode: 53)) == .passThrough)
        fixture.session = UUID()
        fixture.policy.begin(windowNumber: fixture.windowNumber, session: fixture.session, now: 0)
        #expect(fixture.decide(.leftMouseUp, session: oldSession) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
        #expect(fixture.decide(.leftMouseDown) == .passThrough)
        fixture.policy.updateHitFrames([Self.search, Self.icon])
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
    }

    @Test func beginningNewSessionWithoutEndAlsoResetsPendingRelease() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        fixture.session = UUID()
        fixture.policy.begin(windowNumber: fixture.windowNumber, session: fixture.session, now: 0)
        fixture.policy.updateHitFrames([Self.search])
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func insideSearchAndIconPassThrough() {
        var fixture = Fixture()
        for point in [CGPoint(x: 300, y: 50), CGPoint(x: 140, y: 200)] {
            #expect(fixture.decide(.leftMouseDown, point: point) == .passThrough)
            #expect(fixture.decide(.leftMouseUp, point: point) == .passThrough)
        }
    }

    @Test func blankDownDismissesAndMatchingUpIsConsumedExactlyOnce() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        // The caller may hide the window but retains this policy session until up.
        #expect(fixture.decide(.leftMouseUp, point: CGPoint(x: 300, y: 50)) == .consume)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func newerProtectedDownDoesNotInheritPendingRelease() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        #expect(fixture.decide(.leftMouseDown, point: CGPoint(x: 300, y: 50)) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func flippedAndUnflippedContentGiveTheSameHits() {
        for isFlipped in [true, false] {
            var fixture = Fixture()
            let searchPoint = CGPoint(x: 300, y: isFlipped ? 50 : 550)
            let iconPoint = CGPoint(x: 140, y: isFlipped ? 200 : 400)
            let blankPoint = CGPoint(x: 700, y: isFlipped ? 500 : 100)
            #expect(fixture.decide(.leftMouseDown, point: searchPoint, isFlipped: isFlipped) == .passThrough)
            #expect(fixture.decide(.leftMouseDown, point: iconPoint, isFlipped: isFlipped) == .passThrough)
            #expect(fixture.decide(.leftMouseDown, point: blankPoint, isFlipped: isFlipped) == .dismiss)
        }
    }

    @Test func nonzeroContentBoundsOriginNormalizesToRootCoordinates() {
        let bounds = CGRect(x: 40, y: 70, width: 800, height: 600)
        for isFlipped in [true, false] {
            var fixture = Fixture()
            let searchPoint = CGPoint(x: 340, y: isFlipped ? 120 : 620)
            let blankPoint = CGPoint(x: 740, y: isFlipped ? 570 : 170)
            #expect(fixture.decide(.leftMouseDown, point: searchPoint, bounds: bounds, isFlipped: isFlipped) == .passThrough)
            #expect(fixture.decide(.leftMouseDown, point: blankPoint, bounds: bounds, isFlipped: isFlipped) == .dismiss)
        }
    }

    @Test func absentOrClearedFramesPassThrough() {
        var fixture = Fixture()
        fixture.policy.updateHitFrames([])
        #expect(fixture.decide(.leftMouseDown) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
        fixture.policy.updateHitFrames([Self.search])
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        fixture.policy.updateHitFrames([])
        #expect(fixture.decide(.leftMouseUp) == .consume)
    }

    @Test func earlyClicksPassButEscapeAndScrollAreAllowedImmediately() {
        var fixture = Fixture()
        for now in [-1.0, 0.0, 0.349] {
            #expect(fixture.decide(.leftMouseDown, now: now) == .passThrough)
            #expect(fixture.decide(.leftMouseUp, now: now) == .passThrough)
        }
        #expect(fixture.decide(.keyDown(keyCode: 53), now: 0) == .dismiss)
        #expect(fixture.decide(.scroll, now: 0) == .scroll)
        #expect(fixture.decide(.leftMouseDown, now: 0.35) == .dismiss)
        #expect(fixture.decide(.leftMouseUp, now: 0.35) == .consume)
    }

    @Test func escapeDoesNotDependOnHitFramesOrCursorPosition() {
        var fixture = Fixture()
        fixture.policy.updateHitFrames([])
        #expect(fixture.decide(.keyDown(keyCode: 53), point: CGPoint(x: -100, y: -100), now: 0) == .dismiss)
        #expect(fixture.decide(.keyDown(keyCode: 0), now: 0) == .passThrough)
    }

    @Test func pointerEventsOutsideContentPassThrough() {
        var fixture = Fixture()
        for point in [CGPoint(x: -1, y: 10), CGPoint(x: 10, y: -1), CGPoint(x: 801, y: 10), CGPoint(x: 10, y: 601)] {
            #expect(fixture.decide(.leftMouseDown, point: point) == .passThrough)
            #expect(fixture.decide(.scroll, point: point) == .passThrough)
        }
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        #expect(fixture.decide(.leftMouseUp, point: CGPoint(x: -1, y: 10)) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func nonfiniteTimesAndPointsAreIgnoredWithoutClearingPendingRelease() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        let kinds: [LaunchpadInputKind] = [.keyDown(keyCode: 53), .leftMouseDown, .leftMouseUp, .scroll]
        for kind in kinds {
            for now in [TimeInterval.nan, .infinity, -.infinity] {
                #expect(fixture.decide(kind, now: now) == .passThrough)
            }
            for point in [CGPoint(x: CGFloat.nan, y: 10), CGPoint(x: 10, y: CGFloat.infinity)] {
                #expect(fixture.decide(kind, point: point) == .passThrough)
            }
        }
        #expect(fixture.decide(.leftMouseUp) == .consume)
    }

    @Test func invalidBeginEndsPreviousSession() {
        var fixture = Fixture()
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
        fixture.policy.begin(windowNumber: -1, session: fixture.session, now: 0)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
        #expect(fixture.decide(.keyDown(keyCode: 53), windowNumber: -1) == .passThrough)
        for now in [TimeInterval.nan, .infinity, -.infinity] {
            fixture.policy.begin(windowNumber: fixture.windowNumber, session: fixture.session, now: now)
            #expect(fixture.decide(.keyDown(keyCode: 53)) == .passThrough)
        }
    }

    @Test func invalidAndOutOfBoundsOnlyFramesFailSafe() {
        var fixture = Fixture()
        fixture.policy.updateHitFrames([
            .null,
            .infinite,
            .zero,
            CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10),
            CGRect(x: 10, y: 10, width: -5, height: 10),
            CGRect(x: 900, y: 700, width: 100, height: 100),
            CGRect(x: 800, y: 0, width: 100, height: 100)
        ])
        #expect(fixture.decide(.leftMouseDown) == .passThrough)
        #expect(fixture.decide(.leftMouseUp) == .passThrough)
    }

    @Test func validFramesRemainUsableAmongInvalidFrames() {
        var fixture = Fixture()
        fixture.policy.updateHitFrames([.null, .infinite, Self.search])
        #expect(fixture.decide(.leftMouseDown, point: CGPoint(x: 300, y: 50)) == .passThrough)
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
    }

    @Test func partiallyOverlappingFramesAreClippedToRootBounds() {
        var fixture = Fixture()
        fixture.policy.updateHitFrames([CGRect(x: -30, y: -20, width: 80, height: 70)])
        #expect(fixture.decide(.leftMouseDown, point: CGPoint(x: 20, y: 20)) == .passThrough)
        #expect(fixture.decide(.leftMouseDown) == .dismiss)
    }

    @Test func invalidContentBoundsPassPointerEventsThrough() {
        for bounds in [CGRect.zero, .null, .infinite, CGRect(x: CGFloat.nan, y: 0, width: 800, height: 600)] {
            var fixture = Fixture()
            for kind in [LaunchpadInputKind.leftMouseDown, .leftMouseUp, .scroll] {
                #expect(fixture.decide(kind, bounds: bounds) == .passThrough)
            }
        }
    }
}
