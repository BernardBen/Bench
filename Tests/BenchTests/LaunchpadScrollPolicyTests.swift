import Foundation
import Testing
@testable import Bench

struct LaunchpadScrollPolicyTests {
    private func sample(
        _ delta: CGFloat = 0,
        precise: Bool = true,
        phase: LaunchpadScrollSample.Phase = .none,
        momentum: Bool = false,
        at timestamp: TimeInterval = 0
    ) -> LaunchpadScrollSample {
        LaunchpadScrollSample(
            delta: delta,
            isPrecise: precise,
            phase: phase,
            momentum: momentum,
            timestamp: timestamp
        )
    }

    @Test func phasedGestureOwnsDragAndSettlesImmediatelyOnZeroEnd() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(phase: .began)) == [.cancel])
        #expect(policy.handle(sample: sample(24, phase: .changed, at: 0.01)) == [.drag(24)])
        // Explicit gestures have no idle timer, even during a long finger pause.
        #expect(policy.handle(sample: sample(-8, phase: .changed, at: 2)) == [.drag(-8)])
        #expect(policy.handle(sample: sample(phase: .ended, at: 2.01)) == [.settle])
        #expect(policy.handle(sample: sample(phase: .ended, at: 2.02)).isEmpty)
    }

    @Test func beginAndEndIncludeTheirNonzeroDeltasWithoutSignInversion() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(-10, phase: .began)) == [.cancel, .drag(-10)])
        #expect(policy.handle(sample: sample(5, phase: .ended, at: 0.1)) == [.drag(5), .settle])
    }

    @Test func zeroCancellationCancelsWithoutSettlingAndIgnoresTrailingChanges() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(20, phase: .began))
        #expect(policy.handle(sample: sample(phase: .cancelled, at: 0.1)) == [.cancel])
        #expect(policy.handle(sample: sample(20, phase: .changed, at: 0.2)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.3)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .cancelled, at: 0.4)).isEmpty)
    }

    @Test func cancellationDiscardsItsDelta() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(phase: .began))
        #expect(policy.handle(sample: sample(500, phase: .cancelled, at: 0.1)) == [.cancel])
    }

    @Test func momentumNeverDragsStepsOrSettlesTwice() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(50, phase: .began))
        #expect(policy.handle(sample: sample(10, phase: .changed, momentum: true, at: 0.1)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.2)) == [.settle])
        for phase in [LaunchpadScrollSample.Phase.none, .began, .changed, .ended, .cancelled] {
            for precise in [true, false] {
                #expect(policy.handle(sample: sample(100, precise: precise, phase: phase, momentum: true, at: 10)).isEmpty)
            }
        }
        // Ignored momentum cannot move the input clock ahead of the next gesture.
        #expect(policy.handle(sample: sample(phase: .began, at: 0.3)) == [.cancel])
    }

    @Test func newPhaseInterruptsOldPhaseAndSyntheticFallback() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(10)) == [.drag(10), .scheduleSettle(0.18)])
        #expect(policy.handle(sample: sample(20, phase: .began, at: 0.01)) == [.cancel, .drag(20)])
        #expect(policy.handle(sample: sample(-5, phase: .began, at: 0.02)) == [.cancel, .drag(-5)])
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.03)) == [.settle])
    }

    @Test func unphasedTailsCannotStealAnOwnedPhase() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(phase: .began))
        #expect(policy.handle(sample: sample(40, at: 0.1)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.2)) == [.settle])
    }

    @Test func preciseUnphasedInputUsesCompatibleIdleFallback() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(12)) == [.drag(12), .scheduleSettle(0.18)])
        #expect(policy.handle(sample: sample(-3, at: 0.01)) == [.drag(-3), .scheduleSettle(0.18)])
        #expect(policy.handle(sample: sample(at: 0.02)).isEmpty)
        // No fabricated phase end: the caller's revision-guarded timer settles this.
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.03)).isEmpty)
    }

    @Test func wheelAccumulatesRawLinesAndStepsWithExistingDirection() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(0.25, precise: false)).isEmpty)
        #expect(policy.handle(sample: sample(0.25, precise: false, at: 0.01)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.02)) == [.step(1)])
        #expect(policy.handle(sample: sample(-1, precise: false, at: 0.03)) == [.step(-1)])
    }

    @Test func wheelEmitsAtMostOneStepAndDropsBurstBacklog() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(100, precise: false)) == [.step(1)])
        #expect(policy.handle(sample: sample(100, precise: false, at: 0.1)).isEmpty)
        #expect(policy.handle(sample: sample(100, precise: false, at: 0.219)).isEmpty)
        #expect(policy.handle(sample: sample(0.25, precise: false, at: 0.22)).isEmpty)
        #expect(policy.handle(sample: sample(0.75, precise: false, at: 0.23)) == [.step(1)])
    }

    @Test func wheelGateIncludesExactIntervalBoundary() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(1, precise: false)) == [.step(1)])
        #expect(policy.handle(sample: sample(1, precise: false, at: 0.22)) == [.step(1)])
    }

    @Test func directionReversalClearsResidualAndPermitsImmediateCorrection() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(0.75, precise: false)).isEmpty)
        #expect(policy.handle(sample: sample(-0.5, precise: false, at: 0.01)).isEmpty)
        #expect(policy.handle(sample: sample(-0.5, precise: false, at: 0.02)) == [.step(-1)])
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.03)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.04)) == [.step(1)])
    }

    @Test func wheelResidualExpiresAfterIdle() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(0.75, precise: false)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 1)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 1.01)) == [.step(1)])
    }

    @Test func wheelInterruptsDragAndOldEndCannotCommitAgain() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(40, phase: .began))
        #expect(policy.handle(sample: sample(1, precise: false, at: 0.1)) == [.cancel, .step(1)])
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.2)).isEmpty)
    }

    @Test func switchingInputKindsClearsWheelResidualAndThrottle() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(1, precise: false)) == [.step(1)])
        #expect(policy.handle(sample: sample(5, at: 0.01)) == [.drag(5), .scheduleSettle(0.18)])
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.02)) == [.cancel])
        #expect(policy.handle(sample: sample(phase: .began, at: 0.03)) == [.cancel])
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.04)) == [.settle])
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.05)).isEmpty)
    }

    @Test func resetClearsOwnedGestureResidualThrottleAndClock() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(1, precise: false, at: 10))
        policy.reset()
        #expect(policy.handle(sample: sample(1, precise: false)) == [.step(1)])
        _ = policy.handle(sample: sample(phase: .began, at: 1))
        policy.reset()
        #expect(policy.handle(sample: sample(20, phase: .changed, at: 2)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .ended, at: 3)).isEmpty)
        _ = policy.handle(sample: sample(0.75, precise: false, at: 4))
        policy.reset()
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 4.01)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 4.02)) == [.step(1)])
    }

    @Test func staleSamplesCannotTerminateNewerGestureOrRegressThrottleClock() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(phase: .began, at: 10))
        #expect(policy.handle(sample: sample(phase: .ended, at: 9)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .cancelled, at: 9)).isEmpty)
        #expect(policy.handle(sample: sample(5, phase: .changed, at: 11)) == [.drag(5)])
        #expect(policy.handle(sample: sample(phase: .ended, at: 12)) == [.settle])
        #expect(policy.handle(sample: sample(1, precise: false, at: 13)) == [.step(1)])
        #expect(policy.handle(sample: sample(-1, precise: false, at: 12)).isEmpty)
        #expect(policy.handle(sample: sample(1, precise: false, at: 13.1)).isEmpty)
    }

    @Test func invalidDeltaAndTimestampAreIgnoredWithoutChangingState() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(phase: .began, at: 1))
        for phase in [LaunchpadScrollSample.Phase.none, .began, .changed, .ended, .cancelled] {
            for delta in [CGFloat.nan, .infinity, -.infinity] {
                #expect(policy.handle(sample: sample(delta, phase: phase, at: 100)).isEmpty)
            }
            for timestamp in [TimeInterval.nan, .infinity, -.infinity] {
                #expect(policy.handle(sample: sample(10, phase: phase, at: timestamp)).isEmpty)
            }
        }
        #expect(policy.handle(sample: sample(4, phase: .changed, at: 2)) == [.drag(4)])
        #expect(policy.handle(sample: sample(phase: .ended, at: 3)) == [.settle])
    }

    @Test func zeroWheelDoesNotInterruptOrTriggerPendingRemainder() {
        var policy = LaunchpadScrollPolicy()
        _ = policy.handle(sample: sample(phase: .began))
        #expect(policy.handle(sample: sample(precise: false, at: 0.1)).isEmpty)
        #expect(policy.handle(sample: sample(phase: .ended, at: 0.2)) == [.settle])
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.3)).isEmpty)
        #expect(policy.handle(sample: sample(precise: false, at: 0.31)).isEmpty)
        #expect(policy.handle(sample: sample(0.5, precise: false, at: 0.32)) == [.step(1)])
    }

    @Test func finiteExtremeWheelDeltaStillProducesOnlyOneStep() {
        var policy = LaunchpadScrollPolicy()
        #expect(policy.handle(sample: sample(CGFloat.greatestFiniteMagnitude, precise: false)) == [.step(1)])
        #expect(policy.handle(sample: sample(-CGFloat.greatestFiniteMagnitude, precise: false, at: 0.01)) == [.step(-1)])
    }
}
