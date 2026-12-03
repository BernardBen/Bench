import Foundation

/// Deliberately excludes right clicks and other events the overlay does not own.
enum LaunchpadInputKind {
    case keyDown(keyCode: UInt16)
    case leftMouseDown
    case leftMouseUp
    case scroll
}

enum LaunchpadInputDecision: Equatable {
    case passThrough
    case dismiss
    case consume
    case scroll
}

/// Pure routing policy; window visibility, monitors, and dismissal belong to the caller.
struct LaunchpadEventPolicy {
    private struct Scope {
        let windowNumber: Int
        let session: UUID
        let beganAt: TimeInterval
    }

    private var scope: Scope?
    private var hitFrames: [CGRect] = []
    private var consumesNextMouseUp = false
    private static let clickGracePeriod: TimeInterval = 0.35

    init() {}

    /// Every presentation needs a fresh session, including reuse of the same NSWindow.
    mutating func begin(windowNumber: Int, session: UUID, now: TimeInterval) {
        end()
        guard windowNumber >= 0, now.isFinite else { return }
        scope = Scope(windowNumber: windowNumber, session: session, beganAt: now)
    }

    /// Clears geometry and any pending release. To swallow the release after a
    /// dismissing down, retain this session until that up arrives, then call end().
    /// Calling begin() always discards an old session's pending release.
    mutating func end() {
        scope = nil
        hitFrames = []
        consumesNextMouseUp = false
    }

    /// Frames use the SwiftUI root's zero-origin, top-left coordinate space.
    /// Clipping is deferred until decide(), where the current content size is known.
    mutating func updateHitFrames(_ frames: [CGRect]) {
        hitFrames = frames.filter(Self.isUsableRect)
    }

    func isPointInBlankSpace(
        pointInContent: CGPoint,
        contentBounds: CGRect,
        isFlipped: Bool
    ) -> Bool {
        guard let point = Self.topLeftPoint(
            pointInContent,
            contentBounds: contentBounds,
            isFlipped: isFlipped
        ) else { return false }
        let rootBounds = CGRect(origin: .zero, size: contentBounds.size)
        let protectedFrames = hitFrames.compactMap { frame -> CGRect? in
            let clipped = frame.intersection(rootBounds)
            return Self.isUsableRect(clipped) ? clipped : nil
        }
        guard !protectedFrames.isEmpty else { return false }
        return !protectedFrames.contains(where: { $0.contains(point) })
    }

    /// `pointInContent` must already be content-local: the AppKit adapter passes
    /// content.convert(event.locationInWindow, from: nil), NOT locationInWindow.
    /// Normalize bounds origin to zero. Flipped content already has downward y;
    /// otherwise reflect y within contentBounds to match SwiftUI's top-left frames.
    /// A negative event window number represents an event without a window.
    mutating func decide(
        kind: LaunchpadInputKind,
        windowNumber: Int,
        session: UUID,
        pointInContent: CGPoint,
        contentBounds: CGRect,
        isFlipped: Bool,
        now: TimeInterval
    ) -> LaunchpadInputDecision {
        // Scope checks precede all coordinate work and state mutation: an app-wide
        // local monitor must never interpret another window's coordinates or input.
        guard let scope,
              windowNumber >= 0,
              windowNumber == scope.windowNumber,
              session == scope.session,
              now.isFinite,
              pointInContent.x.isFinite,
              pointInContent.y.isFinite else { return .passThrough }

        if case let .keyDown(keyCode) = kind {
            // Escape is not gated by click grace, layout readiness, or cursor position.
            return keyCode == 53 ? .dismiss : .passThrough
        }

        let point = Self.topLeftPoint(
            pointInContent,
            contentBounds: contentBounds,
            isFlipped: isFlipped
        )

        switch kind {
        case .keyDown:
            return .passThrough
        case .scroll:
            return point == nil ? .passThrough : .scroll
        case .leftMouseUp:
            let shouldConsume = consumesNextMouseUp && point != nil
            consumesNextMouseUp = false
            return shouldConsume ? .consume : .passThrough
        case .leftMouseDown:
            // A new down cannot inherit an older click's pending release.
            consumesNextMouseUp = false
            guard let point else { return .passThrough }
            let elapsed = now - scope.beganAt
            guard elapsed.isFinite, elapsed >= Self.clickGracePeriod else {
                return .passThrough
            }

            let rootBounds = CGRect(origin: .zero, size: contentBounds.size)
            let protectedFrames = hitFrames.compactMap { frame -> CGRect? in
                let clipped = frame.intersection(rootBounds)
                return Self.isUsableRect(clipped) ? clipped : nil
            }
            // Missing, invalid, or wholly out-of-root geometry is not evidence of
            // blank space. Wait for usable layout instead of dismissing everything.
            guard !protectedFrames.isEmpty else { return .passThrough }
            guard !protectedFrames.contains(where: { $0.contains(point) }) else {
                return .passThrough
            }
            consumesNextMouseUp = true
            return .dismiss
        }
    }

    private static func topLeftPoint(
        _ point: CGPoint,
        contentBounds: CGRect,
        isFlipped: Bool
    ) -> CGPoint? {
        guard isUsableRect(contentBounds), contentBounds.contains(point) else { return nil }
        let normalized = CGPoint(
            x: point.x - contentBounds.minX,
            y: isFlipped ? point.y - contentBounds.minY : contentBounds.maxY - point.y
        )
        guard normalized.x.isFinite, normalized.y.isFinite else { return nil }
        return normalized
    }

    private static func isUsableRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite &&
            rect.origin.x.isFinite && rect.origin.y.isFinite &&
            rect.size.width.isFinite && rect.size.height.isFinite &&
            rect.size.width > 0 && rect.size.height > 0 &&
            rect.minX.isFinite && rect.minY.isFinite &&
            rect.maxX.isFinite && rect.maxY.isFinite
    }
}
