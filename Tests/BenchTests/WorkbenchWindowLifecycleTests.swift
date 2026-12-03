import Testing
@testable import Bench

private struct FakeWorkbenchFrame: Equatable {
    var x = 0
    var y = 0
    var width = 1120
    var height = 760
}

@MainActor
private final class FakeWorkbenchContent {}

@MainActor
private final class FakeWorkbenchWindow: WorkbenchWindowPresenting {
    var isVisible = false
    var isMiniaturized = false
    var isKeyWindow = false
    var canShow = true
    var savedFrame: FakeWorkbenchFrame?
    var frame = FakeWorkbenchFrame()
    var content: FakeWorkbenchContent? = FakeWorkbenchContent()
    var hasDelegate = true
    var restoreCount = 0
    var centerCount = 0
    var frontCount = 0
    var orderOutCount = 0
    var deminiaturizeCount = 0
    var releaseCount = 0
    var closeCount = 0
    var onClose: (() -> Void)?
    private let record: (String) -> Void

    init(savedFrame: FakeWorkbenchFrame?, record: @escaping (String) -> Void) {
        self.savedFrame = savedFrame
        self.record = record
    }

    func restoreSavedFrame() -> Bool {
        restoreCount += 1
        record("restore")
        guard let savedFrame else { return false }
        frame = savedFrame
        return true
    }

    func center() {
        centerCount += 1
        record("center")
        frame.x = 160
        frame.y = 120
    }

    func deminiaturize() {
        deminiaturizeCount += 1
        record("deminiaturize")
        isMiniaturized = false
        isVisible = true
    }

    func makeKeyAndOrderFront() {
        frontCount += 1
        record("front")
        if canShow {
            isVisible = true
            isKeyWindow = true
        }
    }

    func orderOut() {
        orderOutCount += 1
        record("orderOut")
        isVisible = false
        isKeyWindow = false
    }

    func releaseContentAndDelegate() {
        releaseCount += 1
        record("release")
        content = nil
        hasDelegate = false
    }

    func close() {
        closeCount += 1
        record("close")
        isVisible = false
        isKeyWindow = false
        onClose?()
    }
}

/// No AppModel, NSWindow, NSApplication, permissions, or persisted defaults are
/// constructed. These fakes drive the same lifecycle the real controller owns.
@MainActor
private final class WorkbenchWindowFixture {
    weak var window: FakeWorkbenchWindow?
    var savedFrame: FakeWorkbenchFrame?
    var creationCount = 0
    var activationCount = 0
    var publishedVisible = false
    var visibilityChanges: [Bool] = []
    var events: [String] = []

    lazy var lifecycle = WorkbenchWindowLifecycle(
        makeWindow: { [unowned self] in
            creationCount += 1
            events.append("make")
            let created = FakeWorkbenchWindow(savedFrame: savedFrame) { [weak self] in
                self?.events.append($0)
            }
            window = created
            return created
        },
        activateApplication: { [unowned self] in
            activationCount += 1
            events.append("activate")
        },
        visibilityChanged: { [unowned self] in
            publishedVisible = $0
            visibilityChanges.append($0)
            events.append("visible:\($0)")
        }
    )

    func closeOwnedWindow() {
        guard let window else { return }
        lifecycle.windowWillClose(window)
    }
}

@MainActor
struct WorkbenchWindowLifecycleTests {
    @Test func firstShowCreatesAndCentersOnlyWithoutRestorableFrame() throws {
        let f = WorkbenchWindowFixture()
        #expect(f.creationCount == 0)
        f.lifecycle.show()
        let window = try #require(f.window)
        #expect(f.events == ["make", "restore", "center", "activate", "front", "visible:true"])
        #expect(f.creationCount == 1)
        #expect(f.activationCount == 1)
        #expect(window.isVisible)
        #expect(window.isKeyWindow)
        #expect(!window.isMiniaturized)
        #expect(window.content != nil)
        #expect(f.publishedVisible)
    }

    @Test func savedFrameIncludingZeroOriginIsRestoredWithoutCentering() throws {
        for saved in [FakeWorkbenchFrame(), FakeWorkbenchFrame(x: 2100, y: 240, width: 1200, height: 800)] {
            let f = WorkbenchWindowFixture()
            f.savedFrame = saved
            f.lifecycle.show()
            let window = try #require(f.window)
            #expect(window.frame == saved)
            #expect(window.restoreCount == 1)
            #expect(window.centerCount == 0)
            #expect(f.events == ["make", "restore", "activate", "front", "visible:true"])
        }
    }

    @Test func repeatedShowAndHideShowKeepTheOwnedWindowAndItsMovedFrame() throws {
        let f = WorkbenchWindowFixture()
        f.savedFrame = FakeWorkbenchFrame(x: 100, y: 100)
        f.lifecycle.show()
        let window = try #require(f.window)
        let moved = FakeWorkbenchFrame(x: 2400, y: 180, width: 1300, height: 850)
        window.frame = moved
        f.lifecycle.show()
        f.lifecycle.hide()
        #expect(!window.isVisible)
        #expect(!f.publishedVisible)
        #expect(window.content != nil)
        #expect(window.releaseCount == 0)
        f.lifecycle.show()
        #expect(f.window === window)
        #expect(f.creationCount == 1)
        #expect(window.frame == moved)
        #expect(window.restoreCount == 1)
        #expect(window.centerCount == 0)
        #expect(window.frontCount == 3)
        #expect(window.orderOutCount == 1)
        #expect(f.activationCount == 3)
        #expect(f.visibilityChanges == [true, true, false, true])
    }

    @Test func hideWithoutWindowDoesNotCreateOrActivateOne() {
        let f = WorkbenchWindowFixture()
        f.publishedVisible = true
        f.lifecycle.hide()
        f.lifecycle.hide()
        #expect(f.window == nil)
        #expect(f.creationCount == 0)
        #expect(f.activationCount == 0)
        #expect(!f.publishedVisible)
        #expect(f.visibilityChanges == [false, false])
    }

    @Test func toggleUsesAllActualWindowStateCombinationsNotPublishedVisibility() throws {
        for visible in [false, true] {
            for miniaturized in [false, true] {
                for key in [false, true] {
                    let f = WorkbenchWindowFixture()
                    f.lifecycle.show()
                    let window = try #require(f.window)
                    window.isVisible = visible
                    window.isMiniaturized = miniaturized
                    window.isKeyWindow = key
                    let shouldHide = visible && !miniaturized && key
                    // Deliberately supply the opposite model state. It is output
                    // only and must never decide whether toggle hides or shows.
                    f.publishedVisible = !shouldHide
                    f.events.removeAll()
                    f.lifecycle.toggle()
                    #expect(window.isVisible == !shouldHide)
                    #expect(window.isKeyWindow == !shouldHide)
                    #expect(!window.isMiniaturized)
                    #expect(f.publishedVisible == !shouldHide)
                    #expect(f.creationCount == 1)
                    #expect(window.orderOutCount == (shouldHide ? 1 : 0))
                    #expect(window.frontCount == (shouldHide ? 1 : 2))
                    #expect(f.activationCount == (shouldHide ? 1 : 2))
                    #expect(window.deminiaturizeCount == (miniaturized ? 1 : 0))
                    if shouldHide {
                        #expect(f.events == ["orderOut", "visible:false"])
                    } else {
                        let restore = miniaturized ? ["deminiaturize"] : []
                        #expect(f.events == restore + ["activate", "front", "visible:true"])
                    }
                }
            }
        }
    }

    @Test func toggleWithoutWindowShowsEvenWhenPublishedVisibilityIsStaleTrue() {
        let f = WorkbenchWindowFixture()
        f.publishedVisible = true
        f.lifecycle.toggle()
        #expect(f.creationCount == 1)
        #expect(f.window?.isVisible == true)
        #expect(f.window?.isKeyWindow == true)
        #expect(f.activationCount == 1)
    }

    @Test func showRestoresMinimizedWindowBeforeActivatingWithoutLosingItsFrame() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let window = try #require(f.window)
        let moved = FakeWorkbenchFrame(x: 2200, y: 180)
        window.frame = moved
        window.isMiniaturized = true
        window.isVisible = false
        window.isKeyWindow = false
        f.lifecycle.windowDidMiniaturize(window)
        #expect(!f.publishedVisible)
        #expect(window.orderOutCount == 0) // native miniaturization, not hide
        #expect(window.content != nil)
        f.events.removeAll()
        f.lifecycle.show()
        #expect(f.events == ["deminiaturize", "activate", "front", "visible:true"])
        #expect(window.frame == moved)
        #expect(window.restoreCount == 1)
        #expect(window.centerCount == 1)
        #expect(!window.isMiniaturized)
        #expect(f.publishedVisible)
    }

    @Test func nativeDeminiaturizationUpdatesVisibilityWithoutApplicationActivation() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let window = try #require(f.window)
        window.isMiniaturized = true
        f.lifecycle.windowDidMiniaturize(window)
        window.isMiniaturized = false
        window.isVisible = true
        f.lifecycle.windowDidDeminiaturize(window)
        #expect(f.visibilityChanges == [true, false, true])
        #expect(f.activationCount == 1)
        #expect(window.frontCount == 1)
        #expect(window.orderOutCount == 0)
    }

    @Test func closeReleasesHostingAndWindowThenNextShowCreatesFreshOwnership() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        weak var oldWindow = f.window
        weak var oldContent = f.window?.content
        f.closeOwnedWindow()
        #expect(oldContent == nil)
        #expect(oldWindow == nil)
        #expect(f.window == nil)
        #expect(!f.publishedVisible)
        #expect(Array(f.events.suffix(2)) == ["release", "visible:false"])
        f.savedFrame = FakeWorkbenchFrame(x: 2000, y: 180)
        f.lifecycle.show()
        let replacement = try #require(f.window)
        #expect(f.creationCount == 2)
        #expect(replacement.content != nil)
        #expect(replacement.frame == f.savedFrame)
        #expect(replacement.centerCount == 0)
        #expect(f.publishedVisible)
    }

    @Test func callbacksFromClosedOrUnownedWindowsCannotChangeCurrentOwnership() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let closed = try #require(f.window)
        f.closeOwnedWindow()
        #expect(closed.content == nil)
        #expect(!closed.hasDelegate)
        #expect(!f.lifecycle.owns(closed))
        f.lifecycle.toggle()
        let current = try #require(f.window)
        let foreign = FakeWorkbenchWindow(savedFrame: nil, record: { _ in })
        let changes = f.visibilityChanges
        for stale in [closed, foreign] {
            f.lifecycle.windowDidMiniaturize(stale)
            f.lifecycle.windowDidDeminiaturize(stale)
            f.lifecycle.windowWillClose(stale)
        }
        #expect(f.window === current)
        #expect(f.lifecycle.owns(current))
        #expect(current.content != nil)
        #expect(current.releaseCount == 0)
        #expect(closed.releaseCount == 1)
        #expect(foreign.content != nil)
        #expect(f.visibilityChanges == changes)
    }

    @Test func failedPresentationDoesNotPublishVisibleTrue() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let window = try #require(f.window)
        f.lifecycle.hide()
        window.canShow = false
        f.lifecycle.show()
        #expect(!window.isVisible)
        #expect(!f.publishedVisible)
    }

    @Test func shutdownSynchronouslyReleasesHiddenMinimizedAndVisibleWindows() throws {
        for state in ["visible", "hidden", "minimized"] {
            let f = WorkbenchWindowFixture()
            f.lifecycle.show()
            if state == "hidden" { f.lifecycle.hide() }
            if state == "minimized" {
                f.window?.isMiniaturized = true
                f.window?.isVisible = false
                f.lifecycle.windowDidMiniaturize(try #require(f.window))
            }
            weak var releasedWindow = f.window
            weak var releasedContent = f.window?.content
            f.events.removeAll()
            f.lifecycle.shutdown()
            #expect(f.events == ["orderOut", "release", "close", "visible:false"])
            #expect(releasedContent == nil)
            #expect(releasedWindow == nil)
            #expect(f.window == nil)
            #expect(!f.publishedVisible)
            let events = f.events
            f.lifecycle.shutdown()
            f.lifecycle.show()
            f.lifecycle.hide()
            f.lifecycle.toggle()
            #expect(f.events == events)
            #expect(f.creationCount == 1)
            #expect(f.activationCount == 1)
        }
    }

    @Test func shutdownDetachesDelegateBeforeCloseAndRejectsLateCallbacks() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let old = try #require(f.window)
        f.lifecycle.shutdown()
        #expect(old.content == nil)
        #expect(!old.hasDelegate)
        #expect(old.releaseCount == 1)
        #expect(old.closeCount == 1)
        #expect(!f.lifecycle.owns(old))
        let events = f.events
        f.lifecycle.windowDidMiniaturize(old)
        f.lifecycle.windowDidDeminiaturize(old)
        f.lifecycle.windowWillClose(old)
        #expect(f.events == events)
        #expect(!f.publishedVisible)
    }

    @Test func shutdownRejectsSynchronousCloseReentrancyBeforeReturning() throws {
        let f = WorkbenchWindowFixture()
        f.lifecycle.show()
        let window = try #require(f.window)
        var reentered = false
        window.onClose = { [unowned window] in
            reentered = true
            #expect(!window.hasDelegate)
            #expect(window.content == nil)
            #expect(!f.lifecycle.owns(window))
            // Even a callback already on the stack cannot close twice or
            // resurrect the hosting tree during application termination.
            f.lifecycle.windowWillClose(window)
            f.lifecycle.show()
            f.lifecycle.toggle()
            f.lifecycle.shutdown()
        }
        f.events.removeAll()
        f.lifecycle.shutdown()
        #expect(reentered)
        #expect(f.events == ["orderOut", "release", "close", "visible:false"])
        #expect(window.closeCount == 1)
        #expect(window.releaseCount == 1)
        #expect(f.creationCount == 1)
        #expect(f.activationCount == 1)
        #expect(!f.publishedVisible)
        window.onClose = nil
    }

    @Test func shutdownWithoutWindowDoesNotCreateOrActivateAndCannotReopen() {
        let f = WorkbenchWindowFixture()
        f.publishedVisible = true
        f.lifecycle.shutdown()
        f.lifecycle.show()
        f.lifecycle.toggle()
        #expect(f.events == ["visible:false"])
        #expect(!f.publishedVisible)
        #expect(f.creationCount == 0)
        #expect(f.activationCount == 0)
    }
}
