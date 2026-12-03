import Foundation

/// A failed/locked console must never be presented as a successful foreground UI
/// test. This policy is independent of AppKit so its negative cases are testable.
struct PreviewInspectionEnvironment: Codable, Equatable {
    let screenLocked: Bool?
    let onConsole: Bool?
    let loginComplete: Bool?
    let frontmostBundleIdentifier: String?

    var preventsForegroundInspection: Bool {
        screenLocked == true || onConsole == false || loginComplete == false
            || frontmostBundleIdentifier == "com.apple.loginwindow"
    }
}

enum PreviewFocusEvidence {
    struct Capture {
        let windowIdentifier: String
        let applicationActive: Bool
        let keyWindow: Bool
    }

    static func launchpadVerified(captures: [Capture], environment: PreviewInspectionEnvironment) -> Bool {
        guard !environment.preventsForegroundInspection else { return false }
        let launchpad = captures.filter { $0.windowIdentifier == "BenchLaunchpad" }
        return !launchpad.isEmpty && launchpad.allSatisfy { $0.applicationActive && $0.keyWindow }
    }
}

/// Validate actual grid geometry emitted by SwiftUI, not the mathematical model
/// alone. Off-page neighbors are excluded; partially clipped cells count as an
/// error rather than being silently cropped to the viewport.
enum PreviewGridGeometryEvidence {
    static func visibleFrames(_ frames: [CGRect], in viewport: CGRect) -> [CGRect] {
        guard usable(viewport) else { return [] }
        return frames.filter { frame in
            guard usable(frame) else { return false }
            let overlap = frame.intersection(viewport)
            return !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
        }
    }

    static func problems(frames: [CGRect], viewport: CGRect, expectedCount: Int,
                         expectedCellSize: CGSize, columns: Int = 7, tolerance: CGFloat = 1) -> [String] {
        guard usable(viewport), columns > 0, expectedCount >= 0 else { return ["invalid-geometry-contract"] }
        let visible = visibleFrames(frames, in: viewport)
        var result: [String] = []
        if visible.count != expectedCount { result.append("visible-cell-count:\(visible.count)/\(expectedCount)") }
        let safe = viewport.insetBy(dx: -tolerance, dy: -tolerance)
        if visible.contains(where: { !safe.contains($0) }) { result.append("cell-clipped-by-viewport") }
        if visible.contains(where: { abs($0.width - expectedCellSize.width) > tolerance
            || abs($0.height - expectedCellSize.height) > tolerance }) { result.append("unexpected-cell-size") }
        let rows = clusters(visible.map(\.midY), tolerance: tolerance)
        let cols = clusters(visible.map(\.midX), tolerance: tolerance)
        let expectedRows = expectedCount == 0 ? 0 : (expectedCount - 1) / columns + 1
        if rows.count != expectedRows { result.append("unexpected-row-count:\(rows.count)/\(expectedRows)") }
        if cols.count != min(columns, expectedCount) { result.append("unexpected-column-count:\(cols.count)") }
        for (index, y) in rows.enumerated() {
            let actual = visible.filter { abs($0.midY - y) <= tolerance }.count
            let expected = min(columns, max(0, expectedCount - index * columns))
            if actual != expected { result.append("unexpected-row-occupancy:\(index)") }
        }
        for i in visible.indices {
            for j in visible.indices where j > i {
                let overlap = visible[i].intersection(visible[j])
                if !overlap.isNull && overlap.width > tolerance && overlap.height > tolerance {
                    result.append("overlapping-cells")
                    return result
                }
            }
        }
        return result
    }

    private static func clusters(_ coordinates: [CGFloat], tolerance: CGFloat) -> [CGFloat] {
        var representatives: [CGFloat] = []
        for value in coordinates.sorted() {
            if let last = representatives.last, abs(last - value) <= tolerance { continue }
            representatives.append(value)
        }
        return representatives
    }

    private static func usable(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}
