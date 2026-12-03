import Foundation
import Testing
@testable import Bench

struct PreviewInspectionEvidenceTests {
    private let unlocked = PreviewInspectionEnvironment(screenLocked: false, onConsole: true,
                                                         loginComplete: true, frontmostBundleIdentifier: "com.example.fixture")

    @Test func lockedOrLoginWindowConsolePreventsForegroundInspection() {
        for environment in [
            PreviewInspectionEnvironment(screenLocked: true, onConsole: true, loginComplete: true, frontmostBundleIdentifier: "com.example.fixture"),
            PreviewInspectionEnvironment(screenLocked: nil, onConsole: true, loginComplete: true, frontmostBundleIdentifier: "com.apple.loginwindow"),
            PreviewInspectionEnvironment(screenLocked: false, onConsole: false, loginComplete: true, frontmostBundleIdentifier: "com.example.fixture"),
            PreviewInspectionEnvironment(screenLocked: false, onConsole: true, loginComplete: false, frontmostBundleIdentifier: "com.example.fixture")
        ] { #expect(environment.preventsForegroundInspection) }
        #expect(!unlocked.preventsForegroundInspection)
    }

    @Test func settingsKeyWindowDoesNotProveLaunchpadFocus() {
        let settings = PreviewFocusEvidence.Capture(windowIdentifier: "BenchSettings", applicationActive: true, keyWindow: true)
        let inactive = PreviewFocusEvidence.Capture(windowIdentifier: "BenchLaunchpad", applicationActive: false, keyWindow: false)
        #expect(!PreviewFocusEvidence.launchpadVerified(captures: [], environment: unlocked))
        #expect(!PreviewFocusEvidence.launchpadVerified(captures: [settings], environment: unlocked))
        #expect(!PreviewFocusEvidence.launchpadVerified(captures: [settings, inactive], environment: unlocked))
    }

    @Test func everyLaunchpadCaptureMustBeActiveKeyAndConsoleMustBeUnlocked() {
        let focused = PreviewFocusEvidence.Capture(windowIdentifier: "BenchLaunchpad", applicationActive: true, keyWindow: true)
        let notKey = PreviewFocusEvidence.Capture(windowIdentifier: "BenchLaunchpad", applicationActive: true, keyWindow: false)
        #expect(PreviewFocusEvidence.launchpadVerified(captures: [focused, focused], environment: unlocked))
        #expect(!PreviewFocusEvidence.launchpadVerified(captures: [focused, notKey], environment: unlocked))
        let locked = PreviewInspectionEnvironment(screenLocked: true, onConsole: true, loginComplete: true, frontmostBundleIdentifier: "com.apple.loginwindow")
        #expect(!PreviewFocusEvidence.launchpadVerified(captures: [focused], environment: locked))
    }

    private let viewport = CGRect(x: 0, y: 50, width: 1000, height: 750)
    private let cell = CGSize(width: 100, height: 120)
    private func slots(_ count: Int) -> [CGRect] {
        (0..<count).map { index -> CGRect in
            let x = CGFloat(60 + (index % 7) * 130)
            let y = CGFloat(55 + (index / 7) * 145)
            return CGRect(x: x, y: y, width: 100, height: 120)
        }
    }
    private func problems(_ frames: [CGRect], count: Int = 35) -> [String] {
        PreviewGridGeometryEvidence.problems(frames: frames, viewport: viewport,
                                             expectedCount: count, expectedCellSize: cell)
    }

    @Test func realFrameValidatorAcceptsFullAndSingletonButIgnoresOffPageNeighbors() {
        let full = slots(35)
        let neighbors = full.map { $0.offsetBy(dx: 1000, dy: 0) }
        #expect(problems(full + neighbors).isEmpty)
        #expect(problems(slots(1), count: 1).isEmpty)
        #expect(problems([], count: 0).isEmpty)
    }

    @Test func missingGridOrFifthRowCannotPassOnSearchRectangleAlone() {
        let searchOnly = [CGRect(x: 370, y: 10, width: 260, height: 34)]
        #expect(!problems(searchOnly).isEmpty)
        #expect(!problems(slots(28)).isEmpty)
        #expect(!problems([]).isEmpty)
    }

    @Test func partiallyClippedAndTruncatedCellsAreRejected() {
        var outside = slots(35)
        outside[34] = outside[34].offsetBy(dx: 0, dy: 60)
        #expect(problems(outside).contains("cell-clipped-by-viewport"))
        var truncated = slots(35)
        truncated[34].size.height = 70
        #expect(problems(truncated).contains("unexpected-cell-size"))
    }

    @Test func misplacedRowsAndOverlappingCellsAreRejected() {
        var row = slots(35)
        row[34] = row[34].offsetBy(dx: 0, dy: -25)
        #expect(!problems(row).isEmpty)
        var overlap = slots(35)
        overlap[1] = overlap[0]
        #expect(problems(overlap).contains("overlapping-cells"))
    }
}
