import Foundation
import Testing
@testable import Bench

@MainActor
private final class MenuBarFixture {
    var active = false
    var visible = true
    var reads = 0
    var writes: [Bool] = []
    var queued: [@MainActor () -> Void] = []
    lazy var session = LaunchpadMenuBarSession(
        isAppActive: { [unowned self] in active },
        isVisible: { [unowned self] in reads += 1; return visible },
        setVisible: { [unowned self] in writes.append($0); visible = $0 },
        afterTracking: { [unowned self] in queued.append($0) })
}

@MainActor
struct LaunchpadMenuBarSessionTests {
    @Test func backgroundRequestWaitsForBenchActivation() {
        let f = MenuBarFixture()
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        #expect(f.reads == 0)
        #expect(f.writes.isEmpty)
        #expect(f.queued.isEmpty)
        f.active = true
        f.session.activate(session: id)
        #expect(f.writes == [false])
        #expect(!f.visible)
        #expect(f.queued.count == 1)
        f.session.end()
        #expect(f.writes == [false, true])
    }

    @Test func menuTrackingUnwindIsCorrectedOnceWithoutReactivatingTheApp() {
        let f = MenuBarFixture()
        f.active = true
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        // Simulate AppKit restoring the bar when the status menu unwinds.
        f.visible = true
        f.queued[0]()
        #expect(f.writes == [false, false])
        #expect(!f.visible)
        #expect(f.queued.count == 1) // no polling/retry chain
        f.queued[0]() // even duplicated delivery cannot apply again
        #expect(f.writes == [false, false])
        f.session.end()
        #expect(f.writes == [false, false, true])
    }

    @Test func closingInvalidatesCorrectionBeforeFadeCompletion() {
        let f = MenuBarFixture()
        f.active = true
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        // Host keeps its NSWindow and sessionID while fading; the menu ownership
        // must already have ended before the queued tracking callback arrives.
        f.session.end()
        f.queued[0]()
        f.session.activate(session: id)
        f.session.end()
        #expect(f.visible)
        #expect(f.writes == [false, true])
    }

    @Test func staleActivationAndTrackingCannotTouchReopenedPresentation() {
        let f = MenuBarFixture()
        f.active = true
        let old = UUID(), new = UUID()
        f.session.begin(session: old)
        f.session.activate(session: old)
        f.session.begin(session: new)
        f.session.activate(session: new)
        #expect(f.writes == [false, true, false])
        f.visible = true
        f.queued[0]()
        f.session.activate(session: old)
        #expect(f.visible) // old callbacks did nothing
        f.queued[1]()
        #expect(!f.visible)
        f.session.end()
        #expect(f.writes == [false, true, false, false, true])
    }

    @Test func originallyHiddenMenuStaysHiddenOnClose() {
        let f = MenuBarFixture()
        f.active = true
        f.visible = false
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        f.queued[0]()
        f.session.end()
        #expect(f.writes.isEmpty)
        #expect(!f.visible)
    }

    @Test func repeatedActivationDoesNotOverwriteOriginalVisibility() {
        let f = MenuBarFixture()
        f.active = true
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        f.session.activate(session: id)
        f.visible = true
        f.queued[0]() // superseded correction
        #expect(f.visible)
        f.queued[1]()
        #expect(!f.visible)
        f.session.end()
        #expect(f.visible)
        #expect(f.writes == [false, false, true])
    }

    @Test func queuedCorrectionDoesNotMutateAnotherForegroundAppsMenu() {
        let f = MenuBarFixture()
        f.active = true
        let id = UUID()
        f.session.begin(session: id)
        f.session.activate(session: id)
        f.active = false
        f.visible = true
        f.queued[0]()
        #expect(f.visible)
        #expect(f.writes == [false])
        f.session.end()
        #expect(f.writes == [false])
    }

    @Test func showCancelledBeforeActivationDoesNotRestoreSomeoneElsesState() {
        let f = MenuBarFixture()
        let id = UUID()
        f.session.begin(session: id)
        f.session.end()
        f.active = true
        f.session.activate(session: id)
        #expect(f.reads == 0)
        #expect(f.writes.isEmpty)
        #expect(f.queued.isEmpty)
    }
}
