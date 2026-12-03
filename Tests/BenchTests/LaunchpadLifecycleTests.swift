import AppKit
import Testing
@testable import Bench

@MainActor
private final class FakeLaunchpadPresenter: LaunchpadPresenting {
    var number = 17
    var succeeds = true
    var showCount = 0
    var closeCount = 0
    var inputs: [(LaunchpadWindowInput) -> Bool] = []
    var deactivations: [() -> Void] = []
    var completions: [() -> Void] = []
    var sessions: [UUID] = []
    var indicatorCounts: [Int] = []
    func updatePageCount(_ count: Int) { indicatorCounts.append(count) }

    func show(controller: LaunchpadController, session: UUID,
              onReady: (Int) -> Void, onInput: @escaping (LaunchpadWindowInput) -> Bool,
              onDeactivate: @escaping () -> Void) -> Bool {
        showCount += 1
        sessions.append(session)
        inputs.append(onInput)
        deactivations.append(onDeactivate)
        onReady(number)
        return succeeds
    }
    func hide(animated: Bool, completion: @escaping () -> Void) { completions.append(completion) }
    func closeImmediately() { closeCount += 1 }
}

@MainActor
private final class LaunchpadFixture {
    struct Job {
        var cancelled = false
        let run: @MainActor () -> Void
    }
    let presenter = FakeLaunchpadPresenter()
    var now: TimeInterval = 0
    var jobs: [Job] = []
    var enabledWrites: [Bool] = []
    var policies: [Bool] = []
    var dockPolicies: [Bool] = []
    var launches: [String] = []
    var animations: [() -> Void] = []
    var autoCompleteAnimations = true
    var apps: [LaunchpadApp] = (0..<80).map {
        LaunchpadApp(id: "app-\($0)", url: URL(fileURLWithPath: "/fixture/\($0).app"),
                     name: $0 == 75 ? "Photos" : "App \($0)", keywords: [])
    }
    lazy var controller: LaunchpadController = LaunchpadController(
        enabled: true, presenter: presenter, catalog: { [unowned self] in apps },
        iconLoader: { _ in NSImage(size: NSSize(width: 1, height: 1)) },
        saveEnabled: { [unowned self] in enabledWrites.append($0) },
        applyPolicy: { [unowned self] enabled, dockVisible in
            policies.append(enabled); dockPolicies.append(dockVisible)
        },
        launchApplication: { [unowned self] in
            #expect(controller.presentation.phase == .closed)
            #expect(presenter.closeCount > 0)
            launches.append($0.id)
        }, schedule: { [unowned self] _, work in
            let index = jobs.count
            jobs.append(Job(run: work))
            return { [weak self] in self?.jobs[index].cancelled = true }
        }, clock: { [unowned self] in now },
        animatePage: { [unowned self] changes, completion in
            changes()
            animations.append(completion)
            if autoCompleteAnimations { completion() }
        })

    func input(_ kind: LaunchpadInputKind, window: Int = 17, x: CGFloat = 20,
               y: CGFloat = 20, delta: CGFloat = 0) -> LaunchpadWindowInput {
        LaunchpadWindowInput(kind: kind, windowNumber: window,
                            pointInContent: CGPoint(x: x, y: y),
                            contentBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                            isFlipped: true, scrollDelta: delta)
    }
    func show() {
        controller.show()
        controller.updatePageWidth(1440)
        now = 1
        controller.updateHitFrames([CGRect(x: 600, y: 10, width: 240, height: 40)],
                                   session: presenter.sessions.last!)
    }
}

@MainActor
struct LaunchpadLifecycleTests {
    @Test func showingDoesNotChangeActivationPolicyOrScheduleFocusRetries() {
        let f = LaunchpadFixture()
        f.show()
        #expect(f.controller.presentation.phase == .open)
        #expect(f.jobs.isEmpty)
        #expect(f.policies.isEmpty)
        f.controller.show()
        #expect(f.presenter.showCount == 1)
    }

    @Test func otherBenchWindowEventsPassWithoutChangingPagesOrClosing() {
        let f = LaunchpadFixture()
        f.show()
        let receive = f.presenter.inputs[0]
        #expect(!receive(f.input(.keyDown(keyCode: 53), window: 99)))
        #expect(!receive(f.input(.leftMouseDown, window: 99)))
        #expect(!receive(f.input(.scroll, window: 99, delta: 400)))
        #expect(f.jobs.isEmpty)
        #expect(f.controller.presentation.phase == .open)
    }

    @Test func blankClickConsumesStreamButSearchAndOtherWindowsStayNative() {
        let f = LaunchpadFixture()
        f.show()
        let receive = f.presenter.inputs[0]
        #expect(!receive(f.input(.leftMouseDown, x: 700, y: 20)))
        #expect(receive(f.input(.leftMouseDown)))
        #expect(f.controller.presentation.phase == .closing)
        #expect(receive(f.input(.leftMouseUp)))
        #expect(!receive(f.input(.leftMouseDown, window: 99)))
        f.presenter.completions[0]()
        #expect(f.controller.presentation.phase == .closed)
        #expect(!receive(f.input(.leftMouseDown)))
    }

    @Test func searchCancelsOldSettleAndResetsThirdPage() {
        let f = LaunchpadFixture()
        f.show()
        f.controller.goToPage(2)
        _ = f.presenter.inputs[0](f.input(.scroll, delta: -400))
        #expect(f.jobs.count == 1)
        f.controller.search = "Photos"
        #expect(f.jobs[0].cancelled)
        #expect(f.controller.page == 0)
        #expect(f.controller.pageCount == 1)
        #expect(f.controller.filteredApps.map(\.name) == ["Photos"])
        f.jobs[0].run() // Deliberately execute a cancelled callback to simulate a race.
        #expect(f.controller.page == 0)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func reopeningRejectsOldInputDeactivationAndAnimationCompletion() {
        let f = LaunchpadFixture()
        f.show()
        let oldInput = f.presenter.inputs[0]
        f.controller.hide()
        #expect(f.presenter.completions.count == 1)
        f.controller.toggle()
        #expect(f.controller.presentation.phase == .open)
        #expect(f.presenter.showCount == 2)
        #expect(!oldInput(f.input(.keyDown(keyCode: 53))))
        f.presenter.deactivations[0]()
        f.presenter.completions[0]()
        #expect(f.controller.presentation.phase == .open)
        #expect(f.controller.presentation.id == f.presenter.sessions[1])
    }

    @Test func shutdownCleansSynchronouslyAndStaleSettleCannotMutateNextOpening() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 400))
        f.controller.shutdown()
        #expect(f.jobs[0].cancelled)
        #expect(f.controller.presentation.phase == .closed)
        #expect(f.presenter.closeCount == 1)
        f.show()
        f.jobs[0].run()
        #expect(f.controller.page == 0)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func launchingAnAppCleansUpBeforeExternalLaunchAndCannotRepeatWhileClosed() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 400))
        f.controller.open(f.apps[0])
        #expect(f.launches == ["app-0"])
        #expect(f.jobs[0].cancelled)
        #expect(f.controller.presentation.phase == .closed)
        f.controller.open(f.apps[1])
        #expect(f.launches == ["app-0"])
    }

    @Test func disabledOrFailedPresentationLeavesNoActiveSession() {
        let f = LaunchpadFixture()
        f.show()
        f.controller.enabled = false
        #expect(f.controller.presentation.phase == .closed)
        #expect(f.enabledWrites == [false])
        #expect(f.policies == [false])
        #expect(f.dockPolicies == [false])
        f.controller.show()
        #expect(f.presenter.showCount == 1)
        f.controller.enabled = true
        f.presenter.succeeds = false
        f.controller.show()
        #expect(f.controller.presentation.phase == .closed)
    }

    @Test func oldViewCannotInstallHitFramesIntoNewSession() {
        let f = LaunchpadFixture()
        f.show()
        let oldSession = f.presenter.sessions[0]
        f.controller.shutdown()
        f.show()
        f.now = 2
        f.controller.updateHitFrames([CGRect(x: 0, y: 0, width: 1440, height: 900)], session: oldSession)
        #expect(f.presenter.inputs[1](f.input(.leftMouseDown)))
        #expect(f.controller.presentation.phase == .closing)
    }

    @Test func measuredGridSnapshotRejectsOldSessionAndClearsOnShutdown() {
        let f = LaunchpadFixture()
        f.show()
        let old = f.presenter.sessions[0]
        let frames = [CGRect(x: 100, y: 52, width: 100, height: 140)]
        f.controller.recordObservedGridFrames(frames, session: old)
        #expect(f.controller.observedGridFrames == frames)
        f.controller.shutdown()
        #expect(f.controller.observedGridFrames.isEmpty)
        f.show()
        f.controller.recordObservedGridFrames(frames, session: old)
        #expect(f.controller.observedGridFrames.isEmpty)
        f.controller.recordObservedGridFrames(frames, session: f.presenter.sessions[1])
        #expect(f.controller.observedGridFrames == frames)
    }

    @Test func sameGeometryAfterQueryOrReloadKeepsBlankClickDismissal() {
        let f = LaunchpadFixture()
        f.show()
        // SwiftUI does not emit an equal preference value after these updates.
        f.controller.search = "not found"
        f.controller.search = "still not found"
        f.controller.reload()
        #expect(f.presenter.inputs[0](f.input(.leftMouseDown)))
        #expect(f.controller.presentation.phase == .closing)
    }

    @Test func phasedGestureSettlesOnReleaseAndIgnoresMomentum() {
        let f = LaunchpadFixture()
        f.show()
        func send(_ delta: CGFloat, _ phase: LaunchpadScrollSample.Phase, momentum: Bool = false) {
            var input = f.input(.scroll)
            input.scrollSample = LaunchpadScrollSample(delta: delta, isPrecise: true,
                                                       phase: phase, momentum: momentum, timestamp: f.now)
            _ = f.presenter.inputs[0](input)
            f.now += 0.01
        }
        send(200, .began)
        #expect(f.controller.pagerOffset < 0)
        #expect(f.jobs.isEmpty)
        send(0, .ended)
        #expect(f.controller.page == 1)
        #expect(f.controller.pagerOffset == 0)
        send(500, .changed, momentum: true)
        send(0, .ended, momentum: true)
        #expect(f.controller.page == 1)
        #expect(f.jobs.isEmpty)
    }

    @Test func gestureEndingOutsideContentStillSettlesButOtherWindowsRemainIsolated() {
        let f = LaunchpadFixture()
        f.show()
        var start = f.input(.scroll)
        start.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                   phase: .began, momentum: false, timestamp: 1)
        _ = f.presenter.inputs[0](start)
        var other = f.input(.scroll, window: 99, x: -10, y: 20)
        other.scrollSample = LaunchpadScrollSample(delta: 0, isPrecise: true,
                                                   phase: .ended, momentum: false, timestamp: 2)
        #expect(!f.presenter.inputs[0](other))
        #expect(f.controller.pagerOffset < 0)
        var ending = f.input(.scroll, x: -10, y: 20)
        ending.scrollSample = other.scrollSample
        #expect(f.presenter.inputs[0](ending))
        #expect(f.controller.page == 1)
        #expect(f.controller.pagerOffset == 0)
        #expect(f.jobs.isEmpty)
    }

    @Test func discreteWheelStepsOnceWithoutPixelThresholdOrIdleTimer() {
        let f = LaunchpadFixture()
        f.show()
        var input = f.input(.scroll)
        input.scrollSample = LaunchpadScrollSample(delta: 1, isPrecise: false,
                                                   phase: .none, momentum: false, timestamp: 1)
        _ = f.presenter.inputs[0](input)
        _ = f.presenter.inputs[0](input)
        #expect(f.controller.page == 1)
        #expect(f.jobs.isEmpty)
        input.scrollSample = LaunchpadScrollSample(delta: 1, isPrecise: false,
                                                   phase: .none, momentum: false, timestamp: 1.3)
        _ = f.presenter.inputs[0](input)
        #expect(f.controller.page == 2)
    }

    @Test func searchInvalidatesActivePhasedGestureAndUpdatesIndicatorWidthRequest() {
        let f = LaunchpadFixture()
        f.show()
        var input = f.input(.scroll)
        input.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                   phase: .began, momentum: false, timestamp: 1)
        _ = f.presenter.inputs[0](input)
        f.controller.search = "Photos"
        #expect(f.presenter.indicatorCounts.last == 1)
        f.controller.search = ""
        #expect(f.presenter.indicatorCounts.last == 3)
        input.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                   phase: .ended, momentum: false, timestamp: 2)
        _ = f.presenter.inputs[0](input)
        #expect(f.controller.page == 0)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func overlappingPageRequestsKeepSnapshotsFrozenAndCommitOnlyAtCompletion() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        let initialPages = f.controller.renderedPages
        let initialIDs = initialPages.map { $0.apps.map(\.id) }
        f.controller.goToPage(1)
        try #require(f.animations.count == 1)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 1)
        #expect(f.controller.isPageTransitioning)
        #expect(f.controller.deck.anchorPage == 0)
        #expect(f.controller.renderOffset == -1440)
        #expect(f.controller.renderedPages.map(\.index) == [0, 1, 2])
        #expect(f.controller.renderedPages.prefix(2).map { $0.apps.map(\.id) } == initialIDs)
        let frozenIDs = f.controller.renderedPages.map { $0.apps.map(\.id) }

        // A burst records only its latest target, without retargeting the first
        // slide, changing its content, or committing an unseen logical page.
        f.controller.goToPage(2)
        f.controller.goToPage(0)
        f.controller.goToPage(2)
        #expect(f.animations.count == 1)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 2)
        #expect(f.controller.deck.anchorPage == 0)
        #expect(f.controller.renderOffset == -1440)
        #expect(f.controller.renderedPages.map { $0.apps.map(\.id) } == frozenIDs)
        #expect(f.controller.renderedPages.count <= 4)
        #expect(f.controller.iconCache.hasIcons(for: initialPages.flatMap(\.apps)))

        f.animations[0]()
        try #require(f.animations.count == 2)
        #expect(f.controller.page == 1)
        #expect(f.controller.requestedPage == 2)
        #expect(f.controller.deck.anchorPage == 1)
        #expect(f.controller.renderOffset == -1440)
        #expect(f.controller.isPageTransitioning)
        let secondPages = f.controller.renderedPages
        f.animations[0]() // A repeated old completion must not unlock the second slide.
        #expect(f.animations.count == 2)
        #expect(f.controller.page == 1)
        #expect(f.controller.requestedPage == 2)
        #expect(f.controller.renderedPages == secondPages)
        #expect(f.controller.isPageTransitioning)
        f.animations[1]()
        #expect(f.animations.count == 2)
        #expect(f.controller.page == 2)
        #expect(f.controller.requestedPage == 2)
        #expect(f.controller.deck.anchorPage == 2)
        #expect(f.controller.renderOffset == 0)
        #expect(f.controller.pagerOffset == 0)
        #expect(!f.controller.isPageTransitioning)
        #expect(f.controller.renderedPages.count <= 3)
        #expect(f.controller.renderedPages.first(where: { $0.index == 2 })?.apps.map(\.id)
                == f.apps[70..<80].map(\.id))
    }

    @Test func heldWheelStepsAccumulateFromRequestedRatherThanCommittedPage() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        func step(at timestamp: TimeInterval) {
            var input = f.input(.scroll)
            input.scrollSample = LaunchpadScrollSample(delta: 1, isPrecise: false,
                                                       phase: .none, momentum: false, timestamp: timestamp)
            #expect(f.presenter.inputs[0](input))
        }
        step(at: 1)
        step(at: 1.3)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 2)
        try #require(f.animations.count == 1)
        f.animations[0]()
        try #require(f.animations.count == 2)
        #expect(f.controller.page == 1)
        f.animations[1]()
        #expect(f.controller.page == 2)
        #expect(!f.controller.isPageTransitioning)
    }

    @Test func aSecondPhasedGestureQueuesWithoutRetargetingAHeldSlide() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        f.controller.goToPage(1)
        try #require(f.animations.count == 1)
        let frozenPages = f.controller.renderedPages
        let frozenOffset = f.controller.renderOffset
        func send(_ delta: CGFloat, phase: LaunchpadScrollSample.Phase, time: TimeInterval) {
            var input = f.input(.scroll)
            input.scrollSample = LaunchpadScrollSample(delta: delta, isPrecise: true,
                                                       phase: phase, momentum: false, timestamp: time)
            #expect(f.presenter.inputs[0](input))
        }
        send(200, phase: .began, time: 1)
        send(0, phase: .ended, time: 1.1)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 2)
        #expect(f.animations.count == 1)
        #expect(f.controller.renderOffset == frozenOffset)
        #expect(f.controller.renderedPages == frozenPages)
        f.animations[0]()
        try #require(f.animations.count == 2)
        #expect(f.controller.page == 1)
        #expect(f.controller.requestedPage == 2)
        f.animations[1]()
        #expect(f.controller.page == 2)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
    }

    @Test(arguments: ["search", "resize", "safeArea", "reopen"])
    func invalidatedSlideCompletionCannotCommitOrUnlockANewerSlide(change: String) throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        f.controller.goToPage(1)
        try #require(f.animations.count == 1)
        switch change {
        case "search":
            f.controller.search = "Photos"
            #expect(f.controller.pageCount == 1)
            f.controller.search = ""
        case "resize":
            f.controller.updatePageWidth(1920)
        case "safeArea":
            f.controller.updateSafeArea(LaunchpadSafeArea(bottom: 100, left: 40),
                                        session: f.presenter.sessions[0])
        default:
            f.controller.hide()
            f.controller.toggle()
        }
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 0)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
        f.controller.goToPage(1)
        try #require(f.animations.count == 2)
        let newPages = f.controller.renderedPages
        f.animations[0]()
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 1)
        #expect(f.controller.isPageTransitioning)
        #expect(f.controller.renderOffset == -f.controller.pageWidth)
        #expect(f.controller.renderedPages == newPages)
        f.animations[1]()
        #expect(f.controller.page == 1)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
    }

    @Test func catalogReplacementWaitsUntilFrozenSlideCompletes() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        f.controller.goToPage(1)
        try #require(f.animations.count == 1)
        let frozenPages = f.controller.renderedPages
        f.apps = Array(f.apps.prefix(20))
        f.controller.reload()
        #expect(f.controller.pageCount == 3)
        #expect(f.controller.page == 0)
        #expect(f.controller.renderedPages == frozenPages)
        #expect(f.controller.isPageTransitioning)
        f.animations[0]()
        #expect(f.controller.page == 0)
        #expect(f.controller.pageCount == 1)
        #expect(f.controller.requestedPage == 0)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
        #expect(f.controller.renderedPages.count == 1)
        #expect(f.controller.renderedPages.first?.apps.map(\.id) == f.apps.map(\.id))
    }

    @Test func newestCatalogEqualToDisplayedCancelsOlderDeferredRefresh() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        let original = f.apps
        f.controller.goToPage(1)
        f.apps = Array(original.prefix(20))
        f.controller.reload()
        f.apps = original
        f.controller.reload()
        try #require(f.animations.count == 1)
        f.animations[0]()
        #expect(f.controller.page == 1)
        #expect(f.controller.pageCount == 3)
        #expect(f.controller.apps.map(\.id) == original.map(\.id))
    }

    @Test func explicitDotNavigationDiscardsOldQueuedSyntheticGesture() throws {
        let f = LaunchpadFixture()
        f.autoCompleteAnimations = false
        f.show()
        f.controller.goToPage(1)
        var synthetic = f.input(.scroll)
        synthetic.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                       phase: .none, momentum: false, timestamp: 1,
                                                       isBenchSynthetic: true)
        _ = f.presenter.inputs[0](synthetic)
        f.controller.goToPage(0)
        try #require(f.animations.count == 1)
        f.animations[0]()
        try #require(f.animations.count == 2)
        f.animations[1]()
        #expect(f.controller.page == 0)
        synthetic.scrollSample = LaunchpadScrollSample(delta: 1, isPrecise: true,
                                                       phase: .none, momentum: false, timestamp: 2,
                                                       isBenchSynthetic: true)
        _ = f.presenter.inputs[0](synthetic)
        f.jobs.last?.run()
        #expect(f.controller.requestedPage == 0)
        if f.animations.count > 2 { f.animations[2]() }
        #expect(f.controller.page == 0)
    }

    @Test func cancelledBenchSyntheticProducerHasIdleFallbackEvenWithBeganPhase() {
        let f = LaunchpadFixture()
        f.show()
        var input = f.input(.scroll)
        input.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                   phase: .began, momentum: false, timestamp: 1,
                                                   isBenchSynthetic: true)
        _ = f.presenter.inputs[0](input)
        #expect(f.jobs.count == 1)
        // The smoother cancels on a native momentum event, without synthetic end.
        input.scrollSample = LaunchpadScrollSample(delta: 100, isPrecise: true,
                                                   phase: .changed, momentum: true, timestamp: 1.1)
        _ = f.presenter.inputs[0](input)
        #expect(!f.jobs[0].cancelled)
        f.jobs[0].run()
        #expect(f.controller.page == 1)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func preparationPrioritizesCurrentAndAdjacentPagesWhileWarmCacheStaysBounded() async {
        let f = LaunchpadFixture()
        f.show()
        #expect(f.controller.preparedIconApps.map(\.id) == f.apps.prefix(70).map(\.id))
        f.controller.goToPage(2)
        let expected = Array(f.apps[70..<80]) + Array(f.apps[35..<70])
        #expect(f.controller.preparedIconApps.map(\.id) == expected.map(\.id))
        await f.controller.prepareIcons(session: f.presenter.sessions[0])
        let cached = Set(f.controller.iconCache.images.keys)
        #expect(f.controller.iconCache.images.count <= f.controller.iconCache.capacity)
        #expect(Set(expected.map(\.id)).isSubset(of: cached))
        #expect(f.controller.iconCache.hasIcons(for: expected))
        f.controller.shutdown()
        #expect(f.controller.iconCache.images.isEmpty)
        await f.controller.prepareIcons(session: f.presenter.sessions[0])
        #expect(f.controller.iconCache.images.isEmpty)
    }

    @Test func fittedWholePageRoutesBothWheelAxesToPaging() {
        let f = LaunchpadFixture()
        f.show()
        func input(_ phase: LaunchpadScrollSample.Phase, x: CGFloat, y: CGFloat, time: TimeInterval) -> LaunchpadWindowInput {
            var value = f.input(.scroll, x: 700, y: 200)
            let delta = abs(x) > abs(y) ? x : y
            value.scrollSample = LaunchpadScrollSample(delta: delta, isPrecise: true,
                                                       phase: phase, momentum: false, timestamp: time)
            return value
        }
        // No nested vertical scroller: both input axes share the pager.
        #expect(f.presenter.inputs[0](input(.began, x: 0, y: 200, time: 1)))
        #expect(f.presenter.inputs[0](input(.ended, x: 0, y: 0, time: 1.2)))
        #expect(f.controller.pagerOffset == 0)
        #expect(f.controller.page == 1)
        f.controller.goToPage(0)
        // A zero phase start followed by horizontal movement stays with the pager.
        #expect(f.presenter.inputs[0](input(.began, x: 0, y: 0, time: 2)))
        #expect(f.presenter.inputs[0](input(.changed, x: 200, y: 0, time: 2.1)))
        #expect(f.presenter.inputs[0](input(.ended, x: 0, y: 0, time: 2.2)))
        #expect(f.controller.page == 1)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func newVerticalGestureCancelsEarlierSyntheticPagerFallback() {
        let f = LaunchpadFixture()
        f.show()
        var horizontal = f.input(.scroll, x: 700, y: 200)
        horizontal.scrollSample = LaunchpadScrollSample(delta: 200, isPrecise: true,
                                                        phase: .began, momentum: false, timestamp: 1,
                                                        isBenchSynthetic: true)
        #expect(f.presenter.inputs[0](horizontal))
        #expect(f.jobs.count == 1)
        var vertical = f.input(.scroll, x: 700, y: 200)
        vertical.scrollSample = LaunchpadScrollSample(delta: 20, isPrecise: true,
                                                      phase: .began, momentum: false, timestamp: 1.01)
        #expect(f.presenter.inputs[0](vertical))
        #expect(f.jobs[0].cancelled)
        let currentOffset = f.controller.pagerOffset
        f.jobs[0].run()
        #expect(f.controller.page == 0)
        #expect(f.controller.pagerOffset == currentOffset)
        vertical.scrollSample = LaunchpadScrollSample(delta: 0, isPrecise: true,
                                                      phase: .ended, momentum: false, timestamp: 1.02)
        #expect(f.presenter.inputs[0](vertical))
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func safeAreaRelayoutRejectsOldSessionAndCancelsPagerInput() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 200))
        let active = f.presenter.sessions[0]
        f.controller.updateSafeArea(LaunchpadSafeArea(bottom: 100, left: 40), session: UUID())
        #expect(f.controller.safeArea == LaunchpadSafeArea())
        f.controller.updateSafeArea(LaunchpadSafeArea(bottom: 100, left: 40), session: active)
        #expect(f.controller.safeArea.bottom == 100)
        #expect(f.jobs[0].cancelled)
        #expect(f.controller.pagerOffset == 0)
    }

    @Test func keyboardSelectionMovesAcrossPagesAndReturnLaunchesAfterCleanup() {
        let f = LaunchpadFixture()
        f.show()
        func key(_ code: UInt16) -> Bool { f.presenter.inputs[0](f.input(.keyDown(keyCode: code))) }
        #expect(!key(36)) // Empty query with no selection must not launch an arbitrary app.
        #expect(f.launches.isEmpty)
        #expect(!key(124)) // No grid selection yet: preserve search caret movement.
        #expect(key(125))
        #expect(f.controller.selectedAppID == "app-0")
        for _ in 0..<5 { #expect(key(125)) }
        #expect(f.controller.selectedAppID == "app-35")
        #expect(f.controller.page == 1)
        #expect(key(36))
        #expect(f.launches == ["app-35"])
        #expect(f.controller.presentation.phase == .closed)
        #expect(f.controller.selectedAppID == nil)
    }

    @Test func markedTextModifiedKeysAndOtherWindowsNeverTriggerGridNavigation() {
        let f = LaunchpadFixture()
        f.show()
        var composing = f.input(.keyDown(keyCode: 36))
        composing.hasMarkedText = true
        #expect(!f.presenter.inputs[0](composing))
        var modified = f.input(.keyDown(keyCode: 125))
        modified.hasEditingModifiers = true
        #expect(!f.presenter.inputs[0](modified))
        #expect(!f.presenter.inputs[0](f.input(.keyDown(keyCode: 36), window: 99)))
        #expect(f.controller.selectedAppID == nil)
        #expect(f.launches.isEmpty)
        #expect(f.controller.presentation.phase == .open)
    }

    @Test func catalogRefreshRevealsSelectionThatMovesAcrossPageBoundary() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.keyDown(keyCode: 125)))
        for _ in 0..<34 { _ = f.presenter.inputs[0](f.input(.keyDown(keyCode: 124))) }
        #expect(f.controller.selectedAppID == "app-34")
        #expect(f.controller.page == 0)
        f.apps.insert(LaunchpadApp(id: "new", url: URL(fileURLWithPath: "/fixture/new.app"),
                                  name: "A new app", keywords: []), at: 0)
        f.controller.reload()
        #expect(f.controller.selectedAppID == "app-34")
        #expect(f.controller.page == 1)
        #expect(f.controller.apps(on: f.controller.page).contains { $0.id == "app-34" })
        #expect(f.presenter.inputs[0](f.input(.keyDown(keyCode: 36))))
        #expect(f.launches == ["app-34"])
    }

    @Test func keyboardNavigationCancelsAndResetsPartialDrag() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 200))
        #expect(f.controller.pagerOffset != 0)
        #expect(f.presenter.inputs[0](f.input(.keyDown(keyCode: 125))))
        #expect(f.jobs[0].cancelled)
        #expect(f.controller.pagerOffset == 0)
        f.jobs[0].run()
        #expect(f.controller.page == 0)
        #expect(f.controller.selectedAppID == "app-0")
    }

    @Test func queryResetsKeyboardSelectionAndReturnCanOpenSoleMatch() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.keyDown(keyCode: 125)))
        #expect(f.controller.selectedAppID == "app-0")
        f.controller.search = "Photos"
        #expect(f.controller.selectedAppID == nil)
        #expect(f.presenter.inputs[0](f.input(.keyDown(keyCode: 36))))
        #expect(f.launches == ["app-75"])
    }

    @Test func resizeAndPageSelectionInvalidateQueuedScroll() {
        let f = LaunchpadFixture()
        f.show()
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 400))
        f.controller.updatePageWidth(1920)
        #expect(f.jobs[0].cancelled)
        f.jobs[0].run()
        #expect(f.controller.pagerOffset == 0)
        _ = f.presenter.inputs[0](f.input(.scroll, delta: 400))
        f.controller.goToPage(2)
        #expect(f.jobs[1].cancelled)
        f.jobs[1].run()
        #expect(f.controller.page == 2)
    }
}

struct LaunchpadPresentationSessionTests {
    @Test func duplicateOpenAndOldCompletionAreRejected() {
        var state = LaunchpadPresentationSession()
        let old = state.beginOpening()!
        let duplicate = state.beginOpening()
        #expect(duplicate == nil)
        let opened = state.markOpen(old)
        #expect(opened)
        let closing = state.beginClosing()
        #expect(closing == old)
        #expect(!state.acceptsInput(session: old))
        state.terminate()
        let new = state.beginOpening()!
        let staleFinish = state.finishClosing(old)
        let staleOpen = state.markOpen(old)
        let currentOpen = state.markOpen(new)
        #expect(!staleFinish)
        #expect(!staleOpen)
        #expect(currentOpen)
        #expect(state.acceptsInput(session: new))
    }
}
