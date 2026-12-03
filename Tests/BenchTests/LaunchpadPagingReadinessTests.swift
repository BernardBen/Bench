import AppKit
import Testing
@testable import Bench

/// Only destination icons wait. Source icons finish immediately, allowing tests
/// to prove that a ready source is not translated over an unready destination.
/// Deliberately ignore cancellation until release, like an in-progress I/O call.
private actor PagingIconGate {
    private let blockedIDs: Set<String>
    private var opened = false
    private var entered = false
    private var loads: [CheckedContinuation<Data?, Never>] = []
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []

    init(blockedIDs: Set<String>) { self.blockedIDs = blockedIDs }

    func load(_ app: LaunchpadApp) async -> Data? {
        guard blockedIDs.contains(app.id), !opened else { return nil }
        return await withCheckedContinuation { continuation in
            loads.append(continuation)
            entered = true
            let waiters = entryWaiters
            entryWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    func waitUntilDestinationLoadBegins() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func releaseAll() {
        opened = true
        let pending = loads
        loads.removeAll()
        for continuation in pending { continuation.resume(returning: nil) }
    }
}

@MainActor
private final class PagingReadinessPresenter: LaunchpadPresenting {
    var input: ((LaunchpadWindowInput) -> Bool)?
    func show(controller: LaunchpadController, session: UUID, onReady: (Int) -> Void,
              onInput: @escaping (LaunchpadWindowInput) -> Bool,
              onDeactivate: @escaping () -> Void) -> Bool {
        input = onInput
        onReady(17)
        return true
    }
    func hide(animated: Bool, completion: @escaping () -> Void) { completion() }
    func closeImmediately() { input = nil }
}

@MainActor
private final class PagingReadinessFixture {
    let apps: [LaunchpadApp]
    let gate: PagingIconGate
    let presenter = PagingReadinessPresenter()
    var completions: [() -> Void] = []
    var synchronousLoads = 0

    init() {
        apps = (0..<70).map {
            LaunchpadApp(id: "readiness-\($0)", url: URL(fileURLWithPath: "/__fixture__/\($0).app"),
                         name: $0 == 0 ? "SourceOnly" : "App \($0)", keywords: [])
        }
        gate = PagingIconGate(blockedIDs: Set(apps.dropFirst(35).map(\.id)))
    }

    lazy var controller = LaunchpadController(
        enabled: true, presenter: presenter, catalog: { [unowned self] in apps },
        iconLoader: { [unowned self] _ in
            synchronousLoads += 1
            Issue.record("An injected async loader must never fall back to synchronous icon I/O")
            return NSImage(size: NSSize(width: 1, height: 1))
        }, saveEnabled: { _ in }, applyPolicy: { _, _ in },
        launchApplication: { _ in Issue.record("Readiness tests must not launch applications") },
        schedule: { _, _ in {} }, clock: { 1 },
        animatePage: { [unowned self] changes, completion in
            changes()
            completions.append(completion)
        }, asyncIconLoader: { [gate] app in await gate.load(app) })

    func show() {
        // Set geometry before opening so show-time warming owns a single request.
        controller.updatePageWidth(1440)
        controller.show()
    }

    func scroll(_ delta: CGFloat, phase: LaunchpadScrollSample.Phase, time: TimeInterval) {
        var input = LaunchpadWindowInput(kind: .scroll, windowNumber: 17,
                                        pointInContent: CGPoint(x: 700, y: 200),
                                        contentBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                        isFlipped: true)
        input.scrollSample = LaunchpadScrollSample(delta: delta, isPrecise: true, phase: phase,
                                                   momentum: false, timestamp: time)
        #expect(presenter.input?(input) == true)
    }
}

@MainActor
struct LaunchpadPagingReadinessTests {
    @Test func coldNeighborIsNotRevealedByDragAndSlideWaitsForReadiness() async throws {
        let f = PagingReadinessFixture()
        f.show()
        defer { f.controller.shutdown() }
        await f.gate.waitUntilDestinationLoadBegins()
        let frozenPages = f.controller.renderedPages
        f.scroll(200, phase: .began, time: 1)
        #expect(f.controller.pagerOffset < 0)
        #expect(f.controller.renderOffset == 0)
        #expect(f.controller.page == 0)
        #expect(f.completions.isEmpty)
        f.scroll(0, phase: .ended, time: 1.1)
        // Capture before release; no scheduler timing or sleep is involved.
        let preparation = f.controller.pagePreparationTask
        #expect(preparation != nil)
        #expect(f.controller.isPageTransitioning)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 1)
        #expect(f.controller.renderOffset == 0)
        #expect(f.controller.renderedPages == frozenPages)
        #expect(f.completions.isEmpty)
        await f.gate.releaseAll()
        await preparation?.value

        try #require(f.completions.count == 1)
        #expect(f.synchronousLoads == 0)
        #expect(f.controller.iconCache.hasIcons(for: f.apps))
        #expect(f.controller.pagePreparationTask == nil)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 1)
        #expect(f.controller.renderOffset == -1440)
        #expect(f.controller.renderedPages == frozenPages)
        f.completions[0]()
        #expect(f.controller.page == 1)
        #expect(f.controller.requestedPage == 1)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
    }

    @Test func newerRequestSupersedesBlockedPreparationWithoutStartingAnObsoleteSlide() async {
        let f = PagingReadinessFixture()
        f.show()
        defer { f.controller.shutdown() }
        await f.gate.waitUntilDestinationLoadBegins()
        f.controller.goToPage(1)
        let oldPreparation = f.controller.pagePreparationTask
        #expect(oldPreparation != nil)
        f.controller.goToPage(0)
        let latestPreparation = f.controller.pagePreparationTask
        #expect(f.controller.requestedPage == 0)
        #expect(f.controller.page == 0)
        #expect(f.controller.renderOffset == 0)
        #expect(f.completions.isEmpty)
        await f.gate.releaseAll()
        await oldPreparation?.value
        await latestPreparation?.value
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 0)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
        #expect(f.completions.isEmpty)
        #expect(f.synchronousLoads == 0)
    }

    @Test(arguments: ["search", "shutdown"])
    func invalidatedReadinessCannotStartALateSlide(change: String) async {
        let f = PagingReadinessFixture()
        f.show()
        defer { f.controller.shutdown() }
        await f.gate.waitUntilDestinationLoadBegins()
        f.controller.goToPage(1)
        let preparation = f.controller.pagePreparationTask
        #expect(preparation != nil)
        if change == "search" { f.controller.search = "SourceOnly" }
        else { f.controller.shutdown() }
        #expect(f.controller.pagePreparationTask == nil)
        #expect(!f.controller.isPageTransitioning)
        await f.gate.releaseAll()
        await preparation?.value
        #expect(f.completions.isEmpty)
        #expect(f.controller.page == 0)
        #expect(f.controller.requestedPage == 0)
        #expect(f.controller.renderOffset == 0)
        #expect(!f.controller.isPageTransitioning)
        #expect(f.synchronousLoads == 0)
        if change == "search" {
            #expect(f.controller.pageCount == 1)
            #expect(f.controller.filteredApps.map(\.id) == [f.apps[0].id])
            #expect(f.controller.presentation.phase == .open)
        } else {
            #expect(f.controller.presentation.phase == .closed)
            #expect(f.controller.iconCache.images.isEmpty)
        }
    }
}
