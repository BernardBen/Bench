import AppKit
import CoreFoundation
import Testing
@testable import Bench

@MainActor
private final class MenuHandoffFixture {
    var queue: [@MainActor () -> Void] = []
    var cancelCount = 0
    var openCount = 0
    var closesSynchronously = false
    lazy var handoff: LaunchpadMenuActionHandoff = LaunchpadMenuActionHandoff(
        cancelTracking: { [unowned self] in
            cancelCount += 1
            if closesSynchronously { handoff.menuDidClose() }
        },
        schedule: { [unowned self] in queue.append($0) },
        open: { [unowned self] in openCount += 1 })
}

@MainActor
struct LaunchpadMenuActionHandoffTests {
    @Test func closeAloneDoesNotReleaseObservedSystemTracking() {
        let f = MenuHandoffFixture()
        f.handoff.menuDidBeginTracking()
        f.handoff.menuWillOpen()
        f.handoff.request()
        f.handoff.menuDidClose()
        #expect(f.queue.isEmpty)
        f.handoff.menuDidEndTracking()
        #expect(f.queue.count == 1)
        f.queue[0]()
        #expect(f.openCount == 1)
    }

    @Test func trackingEndBeforeCloseAndActionStillOpensOnce() {
        let f = MenuHandoffFixture()
        f.handoff.menuWillOpen()
        f.handoff.menuDidBeginTracking()
        f.handoff.menuDidEndTracking()
        f.handoff.request()
        #expect(f.queue.isEmpty)
        f.handoff.menuDidClose()
        f.handoff.menuDidEndTracking()
        #expect(f.queue.count == 1)
        f.queue[0]()
        #expect(f.openCount == 1)
    }

    @Test func lateTrackingBeginHoldsQueuedRequestUntilEnd() {
        let f = MenuHandoffFixture()
        f.handoff.request()
        f.handoff.menuDidBeginTracking()
        f.queue[0]()
        #expect(f.openCount == 0)
        f.handoff.menuDidEndTracking()
        #expect(f.queue.count == 2)
        f.queue[1]()
        #expect(f.openCount == 1)
    }

    @Test func actualDefaultSchedulerDoesNotRunInsideTrackingMode() {
        var modes: [RunLoop.Mode?] = []
        let handoff = LaunchpadMenuActionHandoff(cancelTracking: {}, open: {
            modes.append(RunLoop.current.currentMode)
        })
        let keepAlive = Timer(timeInterval: 1, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .eventTracking)
        RunLoop.main.add(keepAlive, forMode: .default)
        defer { keepAlive.invalidate() }
        handoff.menuWillOpen()
        handoff.request()
        handoff.menuDidClose()
        // Drive the production scheduler, not an injected array of callbacks.
        CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString), 0.01, false)
        #expect(modes.isEmpty)
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
        #expect(modes == [.default])
    }

    @Test func actionDuringTrackingWaitsForCloseAndNextTurn() {
        let f = MenuHandoffFixture()
        f.handoff.menuWillOpen()
        f.handoff.request()
        #expect(f.cancelCount == 1)
        #expect(f.queue.isEmpty)
        #expect(f.openCount == 0)
        f.handoff.menuDidClose()
        #expect(f.queue.count == 1)
        #expect(f.openCount == 0)
        f.queue[0]()
        #expect(f.openCount == 1)
    }

    @Test func actionDeliveredAfterMenuDidCloseStillDefersActivation() {
        let f = MenuHandoffFixture()
        f.handoff.menuWillOpen()
        f.handoff.menuDidClose()
        #expect(f.queue.isEmpty)
        f.handoff.request()
        #expect(f.openCount == 0)
        #expect(f.queue.count == 1)
        f.queue[0]()
        #expect(f.openCount == 1)
    }

    @Test func synchronousCancellationAndDuplicateCloseOnlyOpenOnce() {
        let f = MenuHandoffFixture()
        f.closesSynchronously = true
        f.handoff.menuWillOpen()
        f.handoff.request()
        f.handoff.menuDidClose()
        #expect(f.queue.count == 1)
        f.queue[0]()
        f.queue[0]()
        #expect(f.openCount == 1)
    }

    @Test func reopeningMenuInvalidatesAQueuedOlderSelection() {
        let f = MenuHandoffFixture()
        f.closesSynchronously = true
        f.handoff.menuWillOpen()
        f.handoff.request()
        f.handoff.menuWillOpen()
        f.queue[0]()
        #expect(f.openCount == 0)
        f.handoff.request()
        #expect(f.queue.count == 2)
        f.queue[1]()
        #expect(f.openCount == 1)
    }

    @Test func cancellingMenuWithoutSelectingLaunchpadDoesNothing() {
        let f = MenuHandoffFixture()
        f.handoff.menuWillOpen()
        f.handoff.menuDidClose()
        #expect(f.queue.isEmpty)
        #expect(f.openCount == 0)
        #expect(f.cancelCount == 0)
    }

    @Test func settingsSelectionWaitsForCloseAndTrackingEndAndOnlyExecutesOnce() {
        let f = MenuHandoffFixture()
        var settings = 0
        f.handoff.menuWillOpen()
        f.handoff.menuDidBeginTracking()
        f.handoff.request { settings += 1 }
        f.handoff.menuDidClose()
        #expect(f.queue.isEmpty)
        f.handoff.menuDidEndTracking()
        #expect(settings == 0)
        #expect(f.queue.count == 1)
        for action in f.queue { action(); action() }
        #expect(settings == 1 && f.openCount == 0)
    }

    @Test func aNewMenuSelectionNeverExecutesTheOtherAction() {
        let f = MenuHandoffFixture()
        var settings = 0
        f.handoff.request { settings += 1 }
        f.handoff.request()
        for action in f.queue { action() }
        #expect(settings == 0 && f.openCount == 1)
        f.handoff.request()
        f.handoff.request { settings += 1 }
        for action in f.queue { action() }
        #expect(settings == 1 && f.openCount == 1)
    }

    @Test func latestSelectionCoalescesBeforeDispatchInsteadOfDoubleToggle() {
        let f = MenuHandoffFixture()
        f.handoff.request()
        f.handoff.request()
        #expect(f.queue.count == 2)
        f.queue[0]()
        #expect(f.openCount == 0)
        f.queue[1]()
        #expect(f.openCount == 1)
    }

    @Test func entryHandoffAndMenuSessionRunAfterMenuOwnsNoPresentationState() {
        var visible = true
        var active = false
        var tracking = false
        var openingQueue: [@MainActor () -> Void] = []
        var correctionQueue: [@MainActor () -> Void] = []
        var writes: [Bool] = []
        let menuSession = LaunchpadMenuBarSession(
            isAppActive: { active }, isVisible: { visible },
            setVisible: { value in
                #expect(!tracking, "Must never hide the menu bar inside status-menu tracking")
                writes.append(value); visible = value
            }, afterTracking: { correctionQueue.append($0) })
        let handoff = LaunchpadMenuActionHandoff(
            cancelTracking: {}, schedule: { openingQueue.append($0) },
            open: {
                #expect(!tracking)
                let id = UUID()
                menuSession.begin(session: id)
                active = true
                menuSession.activate(session: id)
            })
        // Exercise repeated menu opens, not only the app's startup --launchpad path.
        for iteration in 0..<3 {
            tracking = true
            handoff.menuWillOpen()
            handoff.request()
            #expect(openingQueue.count == iteration)
            visible = true // the system menu restores itself while closing
            tracking = false
            handoff.menuDidClose()
            #expect(writes.count == iteration * 2)
            openingQueue[iteration]()
            #expect(!visible)
            correctionQueue[iteration]()
            #expect(!visible)
            menuSession.end()
            active = false
            #expect(visible)
        }
        #expect(writes == [false, true, false, true, false, true])
    }
}
