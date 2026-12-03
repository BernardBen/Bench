import Foundation

/// AppKit-independent input. Pass NSEvent's already-normalized scrolling delta;
/// natural scrolling must not be inverted again. Wheel deltas remain raw line units.
struct LaunchpadScrollSample {
    enum Phase {
        case none
        case began
        case changed
        case ended
        case cancelled
    }

    let delta: CGFloat
    let isPrecise: Bool
    let phase: Phase
    let momentum: Bool
    let timestamp: TimeInterval
    var isBenchSynthetic: Bool = false
}

/// Pure input interpretation; the caller owns animation, page clamping and timers.
struct LaunchpadScrollPolicy {
    enum Command: Equatable {
        case drag(CGFloat)
        /// Positive means next page, matching the page model's offset -= delta.
        case step(Int)
        case settle
        /// Clear the current drag and invalidate any pending settle revision.
        case cancel
        /// Schedule against the page model revision captured after the preceding drag.
        case scheduleSettle(TimeInterval)
    }

    private enum Gesture {
        case idle
        case phased
        case unphased
    }

    private static let wheelInterval: TimeInterval = 0.22
    private static let fallbackDelay: TimeInterval = 0.18
    private var gesture: Gesture = .idle
    private var lastTimestamp: TimeInterval?
    private var wheelTimestamp: TimeInterval?
    private var wheelRemainder: CGFloat = 0
    private var lastStepTimestamp: TimeInterval?
    private var lastStepDirection = 0

    init() {}

    /// Reset on presentation/search/navigation changes. The caller must also
    /// invalidate scheduled page-model work; this value does not own a scheduler.
    /// Orphan phase changes/endings after reset cannot revive an old gesture.
    mutating func reset() {
        self = Self()
    }

    /// Explicit phases own the gesture until end/cancel (no idle timeout). A new
    /// begin cancels the old drag, including synthetic fallback, before dragging.
    /// All momentum is ignored, so a lift settles once and never flips twice.
    /// Bench's tagged synthetic stream can be cancelled without an end event by
    /// its source engine. Always give that stream the bounded idle fallback, even
    /// when it carries phases; do not mistake it for a physical trackpad gesture.
    mutating func handle(sample: LaunchpadScrollSample) -> [Command] {
        guard sample.delta.isFinite, sample.timestamp.isFinite, !sample.momentum else {
            return []
        }
        // Out-of-order input must not terminate or revive a newer gesture.
        if let lastTimestamp, sample.timestamp < lastTimestamp { return [] }
        lastTimestamp = sample.timestamp

        if sample.isBenchSynthetic {
            guard gesture != .phased else { return [] }
            clearWheel()
            if sample.phase == .cancelled {
                gesture = .idle
                return [.cancel]
            }
            if sample.phase == .ended {
                guard gesture == .unphased || sample.delta != 0 else { return [] }
                gesture = .idle
                return dragCommands(sample.delta) + [.settle]
            }
            guard sample.delta != 0 else { return [] }
            gesture = .unphased
            return [.drag(sample.delta), .scheduleSettle(Self.fallbackDelay)]
        }

        switch sample.phase {
        case .began:
            clearWheel()
            gesture = .phased
            return [.cancel] + dragCommands(sample.delta)
        case .changed:
            guard gesture == .phased else { return [] }
            return dragCommands(sample.delta)
        case .ended:
            guard gesture == .phased else { return [] }
            gesture = .idle
            // A final nonzero sample still belongs to the gesture being settled.
            return dragCommands(sample.delta) + [.settle]
        case .cancelled:
            guard gesture == .phased else { return [] }
            gesture = .idle
            return [.cancel]
        case .none:
            break
        }

        guard sample.delta != 0 else { return [] }
        if sample.isPrecise {
            // Do not let unphased synthetic tails steal an explicitly owned gesture.
            guard gesture != .phased else { return [] }
            clearWheel()
            gesture = .unphased
            return [.drag(sample.delta), .scheduleSettle(Self.fallbackDelay)]
        }

        // A real wheel can interrupt a drag without committing its partial offset.
        var commands: [Command] = []
        if gesture != .idle {
            commands.append(.cancel)
            gesture = .idle
        }
        commands += handleWheel(delta: sample.delta, timestamp: sample.timestamp)
        return commands
    }

    private func dragCommands(_ delta: CGFloat) -> [Command] {
        delta == 0 ? [] : [.drag(delta)]
    }

    /// Accumulate sub-line samples only within a 0.22s burst. Each event produces
    /// at most one page step; excess lines are discarded rather than queued.
    /// Same-direction events inside the rate gate are dropped, not accumulated.
    /// Reversal discards the old residual and may step immediately once it reaches
    /// one line, making intentional correction responsive even during the gate.
    private mutating func handleWheel(delta: CGFloat, timestamp: TimeInterval) -> [Command] {
        let direction = delta > 0 ? 1 : -1
        if let wheelTimestamp, timestamp - wheelTimestamp >= Self.wheelInterval {
            wheelRemainder = 0
        }
        wheelTimestamp = timestamp
        if wheelRemainder != 0, (wheelRemainder > 0) != (delta > 0) {
            wheelRemainder = 0
        }
        if let lastStepTimestamp,
           direction == lastStepDirection,
           timestamp - lastStepTimestamp < Self.wheelInterval {
            wheelRemainder = 0
            return []
        }

        // Saturating each input avoids overflow even for finite extreme deltas.
        wheelRemainder += min(max(delta, -1), 1)
        guard abs(wheelRemainder) >= 1 else { return [] }
        wheelRemainder = 0
        lastStepTimestamp = timestamp
        lastStepDirection = direction
        return [.step(direction)]
    }

    private mutating func clearWheel() {
        wheelTimestamp = nil
        wheelRemainder = 0
        lastStepTimestamp = nil
        lastStepDirection = 0
    }
}
