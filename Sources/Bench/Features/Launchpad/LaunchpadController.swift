import AppKit
import SwiftUI
import QuartzCore

struct LaunchpadApp: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let name: String
    let keywords: [String]
    static func == (lhs: LaunchpadApp, rhs: LaunchpadApp) -> Bool { lhs.id == rhs.id }
}

@MainActor
final class LaunchpadDeckMotion: ObservableObject {
    @Published var translation: CGFloat = 0
}

/// Analytical damped-spring animator driven by a main-runloop display timer.
/// Decoupled from SwiftUI Transaction coalescing so a preceding `withoutAnimation`
/// deck update or final drag sample can never suppress or skip a page slide.
@MainActor
final class LaunchpadSpringDriver {
    private var timer: Timer?
    private var startTime: TimeInterval = 0
    private var from: CGFloat = 0
    private var target: CGFloat = 0
    private var initialVelocity: CGFloat = 0
    private var omega: CGFloat = 13.5
    private var dampingRatio: CGFloat = 0.86
    private var maxDuration: TimeInterval = 0.65
    private var onUpdate: ((CGFloat) -> Void)?
    private var onComplete: (() -> Void)?

    deinit {
        timer?.invalidate()
    }

    func animate(
        from: CGFloat,
        to target: CGFloat,
        initialVelocity: CGFloat = 0,
        omega: CGFloat = 13.5,
        dampingRatio: CGFloat = 0.86,
        maxDuration: TimeInterval = 0.65,
        onUpdate: @escaping (CGFloat) -> Void,
        onComplete: @escaping () -> Void
    ) {
        cancel()
        self.from = from
        self.target = target
        self.initialVelocity = min(max(initialVelocity, -4500), 4500)
        self.omega = omega
        self.dampingRatio = dampingRatio
        self.maxDuration = maxDuration
        self.startTime = CACurrentMediaTime()
        self.onUpdate = onUpdate
        self.onComplete = onComplete

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        onUpdate = nil
        onComplete = nil
    }

    private func step() {
        let t = max(0, CACurrentMediaTime() - startTime)
        let (position, velocity) = Self.evaluate(
            elapsed: t,
            from: from,
            target: target,
            initialVelocity: initialVelocity,
            omega: omega,
            dampingRatio: dampingRatio
        )
        let settled = t >= maxDuration || (abs(position - target) < 0.5 && abs(velocity) < 12.0)
        if settled {
            let finalTarget = target
            let update = onUpdate
            let complete = onComplete
            cancel()
            update?(finalTarget)
            complete?()
        } else {
            onUpdate?(position)
        }
    }

    nonisolated static func evaluate(
        elapsed t: TimeInterval,
        from: CGFloat,
        target: CGFloat,
        initialVelocity v0: CGFloat,
        omega w: CGFloat,
        dampingRatio zeta: CGFloat
    ) -> (position: CGFloat, velocity: CGFloat) {
        let dt = CGFloat(t)
        let x0 = from - target
        if zeta < 0.999 {
            let wd = w * sqrt(1 - zeta * zeta)
            let decay = exp(-zeta * w * dt)
            let a = x0
            let b = (v0 + zeta * w * x0) / wd
            let cosT = cos(wd * dt)
            let sinT = sin(wd * dt)
            let disp = decay * (a * cosT + b * sinT)
            let vel = decay * ((-zeta * w * a + wd * b) * cosT + (-zeta * w * b - wd * a) * sinT)
            return (target + disp, vel)
        } else {
            // Critically damped
            let decay = exp(-w * dt)
            let a = x0
            let b = v0 + w * x0
            let disp = decay * (a + b * dt)
            let vel = decay * (b - w * (a + b * dt))
            return (target + disp, vel)
        }
    }
}

@MainActor
final class LaunchpadController: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            if !enabled { shutdown() }
            saveEnabled(enabled)
            applyPolicy(enabled, launchpadDockVisible)
        }
    }
    private var _pageModel: LaunchpadPageModel
    var pageModel: LaunchpadPageModel { _pageModel }
    /// Opt-in Dock presence for the Bench Launchpad. Persisted independently
    /// of `enabled`; the Dock policy combines both via DockIntegration.reconcile.
    @Published var launchpadDockVisible: Bool {
        didSet {
            guard launchpadDockVisible != oldValue else { return }
            saveDockVisible(launchpadDockVisible)
            applyPolicy(enabled, launchpadDockVisible)
        }
    }
    private(set) var presentation = LaunchpadPresentationSession()
    private var inputPolicy = LaunchpadEventPolicy()
    private var scrollPolicy = LaunchpadScrollPolicy()
    private var scopedWindowNumber: Int?
    /// Observations from actual SwiftUI layout for opt-in own-view inspection.
    /// Not published: recording geometry must not invalidate the render tree.
    private(set) var observedGridFrames: [CGRect] = []
    private var observer: NSObjectProtocol?
    let iconCache: LaunchpadIconCache
    let deckMotion = LaunchpadDeckMotion()
    let dragState = LaunchpadDragState()
    @Published private(set) var openFolderID: String? = nil
    var openFolder: LaunchpadFolder? { openFolderID.flatMap { _pageModel.folder(id: $0) } }
    @Published private(set) var safeArea = LaunchpadSafeArea()
    @Published private(set) var keyboardSelection = LaunchpadKeyboardSelection()
    var selectedAppID: String? { keyboardSelection.selectedID }
    var pageWindow: LaunchpadPageWindow { LaunchpadPageWindow(page: page, pageCount: pageCount) }
    private var _deck = LaunchpadDeckState()
    var deck: LaunchpadDeckState { _deck }
    @Published private(set) var requestedPage = 0
    @Published private(set) var isDeckMoving = false
    var renderedPages: [LaunchpadRenderPage] { _deck.pages }
    var renderOffset: CGFloat { deckMotion.translation }
    var isPageTransitioning: Bool { activePageAnimation != nil || pagePreparationTask != nil }
    var preparedIconApps: [LaunchpadApp] {
        pageWindow.prioritizedIndices.flatMap { pageModel.apps(on: $0) }
    }
    private(set) var pagePreparationTask: Task<Void, Never>?
    private var warmingTask: Task<Void, Never>?
    private var transitionRevision: UInt64 = 0
    private var pendingTarget: Int?
    private var pendingAnimated = true
    private var queuedGesture: LaunchpadPageModel?
    private var cancelSettle: (() -> Void)?
    private var cancelBounce: (() -> Void)?
    private var cancelEdgeFlip: (() -> Void)?
    private var pendingEdgeFlipDirection = 0
    private let presenter: LaunchpadPresenting
    private let persistLayout: ([[LaunchpadGridItem]]) -> Void
    private let catalog: () -> [LaunchpadApp]
    private var asyncCatalog: (@Sendable () async -> [LaunchpadApp])?
    private(set) var catalogTask: Task<Void, Never>?
    private var catalogRevision: UInt64 = 0
    private let saveEnabled: (Bool) -> Void
    private let saveDockVisible: (Bool) -> Void
    private let applyPolicy: (Bool, Bool) -> Void
    private let launchApplication: (LaunchpadApp) -> Void
    private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> (() -> Void)
    private let clock: () -> TimeInterval
    private var activePageAnimation: UUID?
    private let customAnimatePage: ((_ changes: () -> Void, _ completion: @escaping () -> Void) -> Void)?
    private let springDriver = LaunchpadSpringDriver()
    private var dragVelocity: CGFloat = 0
    private var lastDragTimestamp: TimeInterval?
    private var lastDragOffset: CGFloat = 0
    private var deferredCatalog: [LaunchpadApp]?
    private var activationCoordinator: LaunchpadActivationCoordinator?
    private var previousApplication: NSRunningApplication?
    private var menuPreviousApplication: NSRunningApplication?

    func captureMenuForeground() {
        let foreground = NSWorkspace.shared.frontmostApplication
        menuPreviousApplication = foreground?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : foreground
    }

    func resumeLaunchpadActivation() { activationCoordinator?.resume() }

    let columns = 7
    let rows = 5
    var pageSize: Int { columns * rows }
    var page: Int { pageModel.page }
    var pagerOffset: CGFloat { pageModel.offset }
    var pageWidth: CGFloat { pageModel.width }
    var apps: [LaunchpadApp] { pageModel.allApps }
    var filteredApps: [LaunchpadApp] { pageModel.filteredApps }
    var pageCount: Int { pageModel.pageCount }
    var search: String {
        get { pageModel.query }
        set {
            guard newValue != _pageModel.query else { return }
            if openFolderID != nil { openFolderID = nil }
            cancelItemDrag()
            cancelPendingScroll()
            invalidatePageTransition()
            mutatePageModel { $0.setQuery(newValue) }
            if selectedAppID != nil { keyboardSelection.reset() }
            rebuildRestingDeck()
            warmCurrentPages()
            // Retain the last valid hit geometry. Equal result layouts do not
            // re-emit SwiftUI preferences; clearing here would disable dismissal.
        }
    }

    convenience init() {
        self.init(enabled: Defaults.launchpadEnabled,
                  launchpadDockVisible: Defaults.launchpadDockVisible,
                  presenter: LaunchpadWindowHost(), catalog: { [] },
                  iconLoader: { NSWorkspace.shared.icon(forFile: $0.url.path) },
                  saveEnabled: { Defaults.launchpadEnabled = $0 },
                  saveDockVisible: { Defaults.launchpadDockVisible = $0 },
                  applyPolicy: { enabled, dockVisible in
                      DockIntegration.reconcile(launchpadEnabled: enabled, dockVisible: dockVisible)
                  },
                  launchApplication: { app in
                      NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
                  }, schedule: Self.scheduleOnMainQueue, clock: CACurrentMediaTime,
                  asyncIconLoader: { await LaunchpadIconLoader.shared.loadData(for: $0) },
                  savedLayout: LaunchpadLayoutStore.load(),
                  autoGroupUtilities: true,
                  persistLayout: { LaunchpadLayoutStore.save($0) })
        activationCoordinator = LaunchpadActivationCoordinator()
        asyncCatalog = {
            let worker = Task.detached(priority: .utility) {
                LaunchpadCatalog.scan(roots: LaunchpadCatalog.defaultRoots)
            }
            return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        }
        reload()
        observer = NotificationCenter.default.addObserver(
            forName: .benchLaunchpadRequest, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.toggle() }
        }
    }

    /// Tests inject a presenter, catalog, clock, scheduler and side-effect sinks.
    /// This initializer neither creates NSApplication nor reads user data.
    init(enabled: Bool,
         launchpadDockVisible: Bool = false,
         presenter: LaunchpadPresenting,
         catalog: @escaping () -> [LaunchpadApp],
         iconLoader: @escaping (LaunchpadApp) -> NSImage,
         saveEnabled: @escaping (Bool) -> Void,
         saveDockVisible: @escaping (Bool) -> Void = { _ in },
         applyPolicy: @escaping (Bool, Bool) -> Void,
         launchApplication: @escaping (LaunchpadApp) -> Void,
         schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> (() -> Void),
         clock: @escaping () -> TimeInterval,
         asyncCatalog: (@Sendable () async -> [LaunchpadApp])? = nil,
         animatePage: ((_ changes: () -> Void, _ completion: @escaping () -> Void) -> Void)? = nil,
         asyncIconLoader: (@Sendable (LaunchpadApp) async -> Data?)? = nil,
         savedLayout: LaunchpadSavedLayout? = nil,
         autoGroupUtilities: Bool = false,
         persistLayout: @escaping ([[LaunchpadGridItem]]) -> Void = { _ in }) {
        self.enabled = enabled
        self.launchpadDockVisible = launchpadDockVisible
        self.presenter = presenter
        self.persistLayout = persistLayout
        self.catalog = catalog
        self.asyncCatalog = asyncCatalog
        self.iconCache = LaunchpadIconCache(maxCount: 140, loader: iconLoader, asyncDataLoader: asyncIconLoader)
        self.saveEnabled = saveEnabled
        self.saveDockVisible = saveDockVisible
        self.applyPolicy = applyPolicy
        self.launchApplication = launchApplication
        self.schedule = schedule
        self.clock = clock
        self.customAnimatePage = animatePage
        let initialModel = LaunchpadPageModel(
            apps: catalog(),
            savedLayout: savedLayout,
            autoGroupUtilities: autoGroupUtilities
        )
        self._pageModel = initialModel
        self._deck = LaunchpadDeckState(
            anchorPage: 0,
            pages: [LaunchpadRenderPage(index: 0, items: initialModel.items(on: 0))],
            translation: 0
        )
    }

    deinit {
        cancelSettle?()
        cancelBounce?()
        cancelEdgeFlip?()
        catalogTask?.cancel()
        pagePreparationTask?.cancel()
        warmingTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func apps(on index: Int) -> [LaunchpadApp] { pageModel.apps(on: index) }

    func updatePageWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, width != pageWidth else { return }
        cancelPendingScroll()
        invalidatePageTransition()
        mutatePageModel { $0.setWidth(width) }
        rebuildRestingDeck()
        warmCurrentPages()
    }

    func updateSafeArea(_ area: LaunchpadSafeArea, session: UUID) {
        guard presentation.acceptsInput(session: session), safeArea != area else { return }
        cancelPendingScroll()
        invalidatePageTransition()
        mutatePageModel { $0.goToPage($0.page) }
        safeArea = area
        rebuildRestingDeck()
        warmCurrentPages()
    }

    func recordObservedGridFrames(_ frames: [CGRect], session: UUID) {
        guard presentation.acceptsInput(session: session) else { return }
        observedGridFrames = frames
    }

    func updateHitFrames(_ frames: [CGRect], session: UUID) {
        guard presentation.acceptsInput(session: session) else { return }
        inputPolicy.updateHitFrames(frames)
    }

    func isPointInBlankSpace(pointInContent: CGPoint, contentBounds: CGRect, isFlipped: Bool) -> Bool {
        inputPolicy.isPointInBlankSpace(
            pointInContent: pointInContent,
            contentBounds: contentBounds,
            isFlipped: isFlipped
        )
    }

    func reload() {
        cancelCatalogRefresh()
        guard let asyncCatalog else {
            applyCatalog(catalog())
            return
        }
        let revision = catalogRevision
        catalogTask = Task { [weak self] in
            let apps = await asyncCatalog()
            guard !Task.isCancelled, let self, self.catalogRevision == revision else { return }
            self.applyCatalog(apps)
            self.catalogTask = nil
        }
    }

    private func applyCatalog(_ apps: [LaunchpadApp]) {
        // A show-time refresh often returns the same catalog. Do not cancel a
        // gesture or clear warm pages for an identical result.
        let same = pageModel.allApps.count == apps.count && zip(pageModel.allApps, apps).allSatisfy {
            $0.id == $1.id && $0.name == $1.name && $0.keywords == $1.keywords && $0.url == $1.url
        }
        if isPageTransitioning || pageModel.offset != 0 {
            // Every delivered scan supersedes older pending data, even when the
            // latest scan has returned to the currently displayed catalog.
            deferredCatalog = same ? nil : apps
            return
        }
        deferredCatalog = nil
        guard !same else { return }
        cancelPendingScroll()
        invalidatePageTransition()
        mutatePageModel { $0.replaceApps(apps) }
        reconcileKeyboardSelectionAfterCatalog()
        rebuildRestingDeck()
        warmCurrentPages()
    }

    private func reconcileKeyboardSelectionAfterCatalog() {
        keyboardSelection.reconcile(apps: filteredApps)
        guard let selectedID = selectedAppID,
              let index = filteredApps.firstIndex(where: { $0.id == selectedID }) else { return }
        let selectedPage = index / pageSize
        if page != selectedPage {
            // Catalog ordering can move the selected identity across a page
            // boundary. Keep Return's target visible, without an old slide.
            withoutAnimation { mutatePageModel { $0.goToPage(selectedPage) } }
        }
    }

    private func cancelCatalogRefresh() {
        catalogRevision &+= 1
        catalogTask?.cancel()
        catalogTask = nil
    }

    func toggle() {
        guard enabled else { return }
        if activationCoordinator?.isPending == true {
            activationCoordinator?.cancel()
            return
        }
        switch presentation.phase {
        case .closed: show()
        case .opening, .open: hide()
        case .closing:
            shutdown()
            show()
        }
    }

    func show() {
        guard enabled, presentation.phase == .closed else { return }
        guard let activationCoordinator else { showActivated(); return }
        let previous = menuPreviousApplication
        menuPreviousApplication = nil
        activationCoordinator.activate(previous: previous) { [weak self] previous in
            guard let self, self.enabled, self.presentation.phase == .closed else { return }
            self.previousApplication = previous
            self.showActivated()
        }
    }

    private func showActivated() {
        guard enabled, let session = presentation.beginOpening() else { return }
        observedGridFrames = []
        openFolderID = nil
        cancelItemDrag()
        cancelPendingScroll()
        invalidatePageTransition()
        mutatePageModel { $0.reset() }
        if selectedAppID != nil { keyboardSelection.reset() }
        rebuildRestingDeck()
        reload()
        let shown = presenter.show(controller: self, session: session, onReady: { windowNumber in
            scopedWindowNumber = windowNumber
            inputPolicy.begin(windowNumber: windowNumber, session: session, now: clock())
        }, onInput: { [weak self] input in
            self?.handle(input, session: session) ?? false
        }, onDeactivate: { [weak self] in
            guard let self, self.presentation.acceptsInput(session: session) else { return }
            self.hide(restorePrevious: false)
        })
        if shown {
            activePageAnimation = nil
            presentation.markOpen(session)
            warmCurrentPages()
        } else {
            shutdown()
        }
    }

    func hide(restorePrevious: Bool = true) {
        activationCoordinator?.cancel()
        guard let session = presentation.beginClosing() else { return }
        let previous = previousApplication
        previousApplication = nil
        openFolderID = nil
        cancelItemDrag()
        cancelPendingScroll()
        invalidatePageTransition()
        warmingTask?.cancel()
        warmingTask = nil
        iconCache.cancelPendingLoads()
        presenter.hide(animated: true) { [weak self] in
            guard let self, self.presentation.finishClosing(session) else { return }
            self.inputPolicy.end()
            self.scopedWindowNumber = nil
            self.observedGridFrames = []
            self.iconCache.setPinnedApps([])
            self.mutatePageModel { $0.reset() }
            self.keyboardSelection.reset()
            self.rebuildRestingDeck(pin: false)
            if restorePrevious, let previous, !previous.isTerminated, NSApp?.isActive == true {
                previous.activate(options: [])
            }
        }
    }

    /// Termination and application launch must clean up synchronously, without
    /// waiting for an animation completion after the process/event loop is gone.
    func shutdown() {
        activationCoordinator?.cancel()
        previousApplication = nil
        menuPreviousApplication = nil
        openFolderID = nil
        cancelItemDrag()
        cancelCatalogRefresh()
        cancelPendingScroll()
        invalidatePageTransition()
        warmingTask?.cancel()
        warmingTask = nil
        deferredCatalog = nil
        presentation.terminate()
        activePageAnimation = nil
        inputPolicy.end()
        scopedWindowNumber = nil
        observedGridFrames = []
        presenter.closeImmediately()
        iconCache.cancelAndClear()
        mutatePageModel { $0.reset() }
        keyboardSelection.reset()
        rebuildRestingDeck(pin: false)
    }

    func goToPage(_ index: Int) {
        guard presentation.phase != .closing else { return }
        cancelPendingScroll()
        if selectedAppID != nil { keyboardSelection.reset() }
        requestPage(index)
    }

    /// The controller is the only owner of preparation. Await existing work rather
    /// than letting a view task supersede a transition's readiness request.
    func prepareIcons(session: UUID) async {
        guard presentation.acceptsInput(session: session) else { return }
        if let task = pagePreparationTask { await task.value; return }
        if warmingTask == nil { warmCurrentPages() }
        await warmingTask?.value
    }


    func open(_ app: LaunchpadApp) {
        guard let session = presentation.id, presentation.acceptsInput(session: session),
              !isPageTransitioning else { return }
        // Cleanup first: no queued activation can steal focus from the launched app.
        shutdown()
        launchApplication(app)
    }

    func openFolder(_ folder: LaunchpadFolder) {
        guard let session = presentation.id, presentation.acceptsInput(session: session),
              !isPageTransitioning else { return }
        cancelPendingScroll()
        openFolderID = folder.id
        let apps = folder.apps
        iconCache.setPinnedApps(deck.pages.flatMap(\.apps) + apps)
        if !iconCache.hasIcons(for: apps) && !iconCache.prepareSynchronouslyIfAvailable(apps: apps) {
            Task { [weak self] in
                await self?.iconCache.prepare(apps: apps)
            }
        }
    }

    func closeFolder() {
        guard openFolderID != nil else { return }
        openFolderID = nil
    }

    func renameFolder(id: String, name: String) {
        var changed = false
        mutatePageModel { changed = $0.renameFolder(id: id, name: name) }
        guard changed else { return }
        persistLayout(_pageModel.layoutPages)
        rebuildRestingDeck()
    }

    // MARK: - Drag-and-Drop (Reorder, Cross-Page, Folder Merge & Extraction)

    func itemAt(topLeftPoint: CGPoint, layout: LaunchpadLayout) -> (item: LaunchpadGridItem, page: Int, slot: Int)? {
        guard !_pageModel.isSearching, !isPageTransitioning, openFolderID == nil else { return nil }
        let items = _pageModel.items(on: page)
        for slot in layout.slots {
            guard items.indices.contains(slot.index) else { continue }
            let rect = slot.cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY)
            if rect.contains(topLeftPoint) {
                return (items[slot.index], page, slot.index)
            }
        }
        return nil
    }

    func folderAppAt(topLeftPoint: CGPoint, layout: LaunchpadLayout) -> (folderID: String, app: LaunchpadApp, index: Int)? {
        guard let folder = openFolder else { return nil }
        let panel = LaunchpadFolderPanelLayout(containerSize: layout.size, baseLayout: layout, appCount: folder.apps.count)
        guard let idx = panel.appIndex(at: topLeftPoint, appCount: folder.apps.count) else { return nil }
        return (folder.id, folder.apps[idx], idx)
    }

    func beginItemDrag(item: LaunchpadGridItem, sourceFolderID: String?, at topLeftPoint: CGPoint) {
        cancelPendingScroll()
        cancelEdgeFlipTimer()
        dragState.draggedItem = item
        dragState.sourceFolderID = sourceFolderID
        dragState.cursorTopLeft = topLeftPoint
        dragState.mergeTargetItemID = nil
    }

    func updateItemDrag(to topLeftPoint: CGPoint, layout: LaunchpadLayout) {
        guard let dragged = dragState.draggedItem else { return }
        dragState.cursorTopLeft = topLeftPoint

        // Case 1: Dragging an app inside an open folder
        if let folderID = dragState.sourceFolderID, case .app(let draggedApp) = dragged {
            let folderCount = _pageModel.folder(id: folderID)?.apps.count ?? 1
            let panel = LaunchpadFolderPanelLayout(containerSize: layout.size, baseLayout: layout, appCount: folderCount)
            if !panel.panelFrame.insetBy(dx: -14, dy: -14).contains(topLeftPoint) {
                // Dragged out of folder panel: extract to main grid and close folder.
                let destSlot = nearestSlotIndex(at: topLeftPoint, layout: layout, itemCount: _pageModel.items(on: page).count)
                var extracted = false
                mutatePageModel {
                    extracted = $0.removeAppFromFolder(folderID: folderID, appID: draggedApp.id, toPage: $0.page, slot: destSlot)
                }
                openFolderID = nil
                dragState.sourceFolderID = nil
                if extracted {
                    persistLayout(_pageModel.layoutPages)
                    rebuildRestingDeck()
                }
                return
            }
            if let folder = _pageModel.folder(id: folderID),
               let fromIdx = folder.apps.firstIndex(where: { $0.id == draggedApp.id }),
               let targetIdx = panel.appIndex(at: topLeftPoint, appCount: folder.apps.count),
               targetIdx != fromIdx {
                var moved = false
                mutatePageModel {
                    moved = $0.moveAppWithinFolder(folderID: folderID, from: fromIdx, to: targetIdx)
                }
                if moved {
                    persistLayout(_pageModel.layoutPages)
                    rebuildRestingDeck()
                }
            }
            return
        }

        // Case 2: Dragging on the main grid
        let edgeMargin: CGFloat = 60
        if topLeftPoint.x < edgeMargin && page > 0 {
            scheduleEdgeFlip(direction: -1, layout: layout)
        } else if topLeftPoint.x > layout.size.width - edgeMargin && page < pageCount - 1 {
            scheduleEdgeFlip(direction: 1, layout: layout)
        } else {
            cancelEdgeFlipTimer()
        }

        guard !isPageTransitioning,
              let currentLoc = _pageModel.slotLocation(ofItemID: dragged.id) else { return }
        let items = _pageModel.items(on: page)
        guard !items.isEmpty else { return }

        // 1. When dragging an app directly over another app/folder icon, highlight
        // the merge halo and NEVER push the target icon away.
        if case .app = dragged {
            for slot in layout.slots {
                guard items.indices.contains(slot.index) else { continue }
                let iconRect = slot.iconFrame.offsetBy(
                    dx: layout.gridFrame.minX + slot.cellFrame.minX,
                    dy: layout.gridFrame.minY + slot.cellFrame.minY
                ).insetBy(dx: -4, dy: -4)
                guard iconRect.contains(topLeftPoint) else { continue }
                let targetItem = items[slot.index]
                if targetItem.id == dragged.id {
                    if dragState.mergeTargetItemID != nil { dragState.mergeTargetItemID = nil }
                } else if dragState.mergeTargetItemID != targetItem.id {
                    dragState.mergeTargetItemID = targetItem.id
                }
                return
            }
        }

        // 2. Cursor is in a gap between icons (or dragging a folder): gap-based
        // live reorder that only shifts when crossing past an icon's far side.
        if dragState.mergeTargetItemID != nil { dragState.mergeTargetItemID = nil }
        let reorderBounds = layout.gridFrame.insetBy(dx: -40, dy: -20)
        guard reorderBounds.contains(topLeftPoint) else { return }

        let rowPitch = max(1, layout.cellHeight + layout.rowSpacing)
        let row = min(
            max(Int(floor((topLeftPoint.y - layout.gridFrame.minY) / rowPitch)), 0),
            LaunchpadLayout.rowCount - 1
        )
        var boundaryCol = 0
        for col in 0..<LaunchpadLayout.columnCount {
            let slotIdx = row * LaunchpadLayout.columnCount + col
            let slot = layout.slots[slotIdx]
            let iconMidX = layout.gridFrame.minX + slot.cellFrame.minX + slot.iconFrame.midX
            if topLeftPoint.x > iconMidX {
                boundaryCol = col + 1
            } else {
                break
            }
        }
        let boundary = min(row * LaunchpadLayout.columnCount + boundaryCol, items.count)
        let destSlot: Int
        if currentLoc.page == page {
            let adjusted = currentLoc.slot < boundary ? boundary - 1 : boundary
            destSlot = min(max(adjusted, 0), items.count - 1)
            guard destSlot != currentLoc.slot else { return }
        } else {
            destSlot = min(max(boundary, 0), items.count)
        }

        var moved = false
        mutatePageModel {
            moved = $0.moveItem(fromPage: currentLoc.page, slot: currentLoc.slot, toPage: $0.page, slot: destSlot)
        }
        if moved {
            rebuildRestingDeck()
        }
    }

    func endItemDrag(at topLeftPoint: CGPoint, layout: LaunchpadLayout) {
        cancelEdgeFlipTimer()
        defer { dragState.reset() }
        guard let dragged = dragState.draggedItem else { return }

        if dragState.sourceFolderID == nil,
           let targetID = dragState.mergeTargetItemID,
           let sourceLoc = _pageModel.slotLocation(ofItemID: dragged.id),
           let targetLoc = _pageModel.slotLocation(ofItemID: targetID) {
            var mergedFolderID: String?
            mutatePageModel {
                mergedFolderID = $0.mergeAppIntoSlot(
                    sourcePage: sourceLoc.page,
                    sourceSlot: sourceLoc.slot,
                    targetPage: targetLoc.page,
                    targetSlot: targetLoc.slot
                )
            }
            if mergedFolderID != nil {
                persistLayout(_pageModel.layoutPages)
                rebuildRestingDeck()
                return
            }
        }

        persistLayout(_pageModel.layoutPages)
    }

    func cancelItemDrag() {
        cancelEdgeFlipTimer()
        dragState.reset()
    }

    private func scheduleEdgeFlip(direction: Int, layout: LaunchpadLayout) {
        guard pendingEdgeFlipDirection != direction else { return }
        cancelEdgeFlipTimer()
        pendingEdgeFlipDirection = direction
        cancelEdgeFlip = schedule(0.45) { [weak self] in
            guard let self, let dragged = self.dragState.draggedItem,
                  self.dragState.sourceFolderID == nil else { return }
            self.cancelEdgeFlip = nil
            self.pendingEdgeFlipDirection = 0
            let nextPage = min(max(self.page + direction, 0), self.pageCount - 1)
            guard nextPage != self.page,
                  let sourceLoc = self._pageModel.slotLocation(ofItemID: dragged.id) else { return }
            let destSlot = direction > 0 ? 0 : self._pageModel.items(on: nextPage).count
            var moved = false
            self.mutatePageModel {
                moved = $0.moveItem(fromPage: sourceLoc.page, slot: sourceLoc.slot, toPage: nextPage, slot: destSlot)
            }
            if moved {
                self.persistLayout(self._pageModel.layoutPages)
                self.requestPage(nextPage)
            }
        }
    }

    private func cancelEdgeFlipTimer() {
        cancelEdgeFlip?()
        cancelEdgeFlip = nil
        pendingEdgeFlipDirection = 0
    }

    private func nearestSlotIndex(at topLeftPoint: CGPoint, layout: LaunchpadLayout, itemCount: Int) -> Int {
        for slot in layout.slots {
            let rect = slot.cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY)
            if rect.contains(topLeftPoint) {
                return min(slot.index, itemCount)
            }
        }
        return itemCount
    }

    private func handle(_ input: LaunchpadWindowInput, session: UUID) -> Bool {
        guard presentation.id == session, scopedWindowNumber == input.windowNumber else { return false }
        // While fading, this window still owns the click stream. Never deliver new
        // icon clicks to a view that is closing (or let the underlying window act).
        if presentation.phase == .closing { return true }
        if case .leftMouseDown = input.kind { keyboardSelection.reset() }
        if case .keyDown(let keyCode) = input.kind {
            if openFolderID != nil {
                if keyCode == 53 { // Escape closes folder first
                    closeFolder()
                    return true
                }
                return false
            }
            // Preserve IME candidate acceptance/cancellation and modified text edits.
            if input.hasMarkedText || input.hasEditingModifiers { return false }
            if (keyCode == 36 || keyCode == 76), selectedAppID == nil,
               search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            let outcome = keyboardSelection.handle(keyCode: keyCode, apps: filteredApps,
                                                    page: requestedPage, pageSize: pageSize, columns: columns)
            switch outcome {
            case .passThrough: break
            case .select(let index):
                cancelPendingScroll()
                let targetPage = index / pageSize
                requestPage(targetPage)
                return true
            case .open(let index):
                guard filteredApps.indices.contains(index) else { return false }
                open(filteredApps[index])
                return true
            }
        }
        // A fitted seven-by-five page has no nested scroll view. Both wheel
        // axes feed the pager; there is no vertical-content ownership to hand off.
        let routedSample = input.scrollSample
        // An owned gesture must end even if the pointer leaves the content (for
        // example onto another screen). The pure policy rejects orphan endings.
        if case .scroll = input.kind, let sample = routedSample,
           sample.phase == .ended || sample.phase == .cancelled {
            handleScroll(sample, session: session)
            return true
        }
        let decision = inputPolicy.decide(
            kind: input.kind, windowNumber: input.windowNumber, session: session,
            pointInContent: input.pointInContent, contentBounds: input.contentBounds,
            isFlipped: input.isFlipped, now: clock())
        switch decision {
        case .passThrough: return false
        case .consume: return true
        case .dismiss:
            LaunchpadMenuTrace.record("input.dismiss", session: session,
                                      fields: ["kind": String(describing: input.kind), "point": NSStringFromPoint(input.pointInContent)])
            hide()
            return true
        case .scroll:
            guard openFolderID == nil else { return false }
            guard presentation.acceptsInput(session: session), !filteredApps.isEmpty else { return false }
            let sample = routedSample ?? LaunchpadScrollSample(
                delta: input.scrollDelta, isPrecise: true, phase: .none,
                momentum: false, timestamp: clock())
            handleScroll(sample, session: session)
            return true
        }
    }

    private func handleScroll(_ sample: LaunchpadScrollSample, session: UUID) {
        if sample.delta != 0, !sample.momentum, selectedAppID != nil { keyboardSelection.reset() }
        let commands = scrollPolicy.handle(sample: sample)
        for command in commands {
            switch command {
            case .cancel:
                cancelScheduledSettle()
                resetDragVelocity()
                if isPageTransitioning {
                    var next = _pageModel
                    next.goToPage(requestedPage)
                    queuedGesture = next
                } else {
                    queuedGesture = nil
                    mutatePageModel(publish: false) { $0.goToPage($0.page) }
                    withoutAnimation { setDeckTranslation(0) }
                    setDeckMoving(false)
                }
            case .drag(let delta):
                cancelScheduledSettle()
                // Accumulate a new gesture separately while the existing slide
                // owns the visible translation. Its final target is coalesced.
                if isPageTransitioning || queuedGesture != nil {
                    if queuedGesture == nil {
                        var next = _pageModel
                        next.goToPage(requestedPage)
                        queuedGesture = next
                    }
                    queuedGesture?.drag(delta: delta)
                    continue
                }
                mutatePageModel(publish: false) { $0.drag(delta: delta) }
                let neighbor = min(max(page + (_pageModel.offset < 0 ? 1 : -1), 0), pageCount - 1)
                if iconCache.hasIcons(for: _pageModel.apps(on: neighbor)) {
                    recordDragVelocity(offset: _pageModel.offset, timestamp: sample.timestamp)
                    setDeckMoving(true)
                    withoutAnimation { setDeckTranslation(_pageModel.offset) }
                } else {
                    // Do not reveal a blank incoming page. The gesture still
                    // accumulates; its requested target is prepared before sliding.
                    warmCurrentPages()
                }
            case .step(let direction):
                cancelScheduledSettle()
                queuedGesture = nil
                let target = min(max(requestedPage + direction, 0), pageCount - 1)
                if target == requestedPage {
                    triggerEdgeBounce(direction: direction, session: session)
                } else {
                    requestPage(target)
                }
            case .settle:
                cancelScheduledSettle()
                guard !isPageTransitioning || queuedGesture != nil else { continue }
                settleGesture()
            case .scheduleSettle(let delay):
                cancelScheduledSettle()
                let revision = queuedGesture?.revision ?? pageModel.revision
                cancelSettle = schedule(delay) { [weak self] in
                    guard let self, self.presentation.acceptsInput(session: session),
                          (self.queuedGesture?.revision ?? self.pageModel.revision) == revision else { return }
                    self.cancelSettle = nil
                    self.settleGesture()
                }
            }
        }
    }

    private func settleGesture() {
        var settled = queuedGesture ?? pageModel
        queuedGesture = nil
        settled.settle(revision: settled.revision, velocity: dragVelocity)
        requestPage(settled.page)
    }

    private func mutatePageModel(publish: Bool = true, _ body: (inout LaunchpadPageModel) -> Void) {
        let oldPageCount = _pageModel.pageCount
        if publish { objectWillChange.send() }
        body(&_pageModel)
        if oldPageCount != _pageModel.pageCount {
            presenter.updatePageCount(_pageModel.pageCount)
        }
    }

    private func setDeckStructure(anchorPage: Int, pages: [LaunchpadRenderPage], translation: CGFloat) {
        let structureChanged = _deck.anchorPage != anchorPage || _deck.pages != pages
        if structureChanged { objectWillChange.send() }
        _deck = LaunchpadDeckState(anchorPage: anchorPage, pages: pages, translation: translation)
        if deckMotion.translation != translation {
            deckMotion.translation = translation
        }
    }

    private func setDeckTranslation(_ translation: CGFloat) {
        _deck.translation = translation
        if deckMotion.translation != translation {
            deckMotion.translation = translation
        }
    }

    private func setDeckMoving(_ moving: Bool) {
        if isDeckMoving != moving {
            isDeckMoving = moving
        }
    }

    private func withoutAnimation(_ changes: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, changes)
    }

    private func snapshots(around current: Int) -> [LaunchpadRenderPage] {
        LaunchpadPageWindow(page: current, pageCount: pageCount).indices.map {
            LaunchpadRenderPage(index: $0, items: pageModel.items(on: $0))
        }
    }

    private func rebuildRestingDeck(pin: Bool = true) {
        requestedPage = page
        let pages = snapshots(around: page)
        withoutAnimation { setDeckStructure(anchorPage: page, pages: pages, translation: 0) }
        setDeckMoving(false)
        if pin { iconCache.setPinnedApps(pages.flatMap(\.apps)) }
    }

    private func warmCurrentPages() {
        guard let session = presentation.id, presentation.acceptsInput(session: session),
              !isPageTransitioning, warmingTask == nil else { return }
        let apps = preparedIconApps
        iconCache.setPinnedApps(deck.pages.flatMap(\.apps))
        if iconCache.hasIcons(for: apps) { return }
        if iconCache.prepareSynchronouslyIfAvailable(apps: apps) { return }
        let revision = transitionRevision
        warmingTask = Task { [weak self] in
            guard let self else { return }
            await self.iconCache.prepare(apps: apps)
            guard !Task.isCancelled, self.transitionRevision == revision,
                  self.presentation.acceptsInput(session: session) else { return }
            self.warmingTask = nil
        }
    }

    private func requestPage(_ index: Int, animated: Bool = true) {
        let target = min(max(index, 0), pageCount - 1)
        requestedPage = target
        pendingTarget = target
        pendingAnimated = animated
        guard activePageAnimation == nil else { return }
        // Replace only the caller/waiter, not the cache's shared same-ID workers.
        transitionRevision &+= 1
        pagePreparationTask?.cancel()
        pagePreparationTask = nil
        warmingTask?.cancel()
        warmingTask = nil
        beginPendingTransition()
    }

    private func beginPendingTransition() {
        guard activePageAnimation == nil, let target = pendingTarget else { return }
        let animated = pendingAnimated && abs(target - page) <= 1
        let revision = transitionRevision
        let session = presentation.id
        let from = page
        // Mount the next neighbor before this slide. A queued adjacent slide
        // then moves an existing view instead of inserting its destination at
        // the final animation offset in the same SwiftUI transaction.
        let sourceIndices = LaunchpadPageWindow(page: from, pageCount: pageCount).indices
        let targetIndices = LaunchpadPageWindow(page: target, pageCount: pageCount).indices
        let indices = animated ? Array(Set(sourceIndices + targetIndices)).sorted() : Array(Set([from, target])).sorted()
        let pages = indices.map { LaunchpadRenderPage(index: $0, items: pageModel.items(on: $0)) }
        // Only source + destination can be visible during the slide. Pin them
        // first, but don't wait for a cold offscreen neighbor to finish loading.
        let required = pageModel.apps(on: from) + pageModel.apps(on: target)
        iconCache.setPinnedApps(required)
        if iconCache.hasIcons(for: required) || iconCache.prepareSynchronouslyIfAvailable(apps: required) {
            beginSlide(from: from, target: target, pages: pages, animated: animated, revision: revision, session: session)
            return
        }
        pagePreparationTask = Task { [weak self] in
            guard let self else { return }
            await self.iconCache.prepare(apps: required)
            guard !Task.isCancelled, self.transitionRevision == revision,
                  self.presentation.id == session, self.pendingTarget == target,
                  self.iconCache.hasIcons(for: required) else { return }
            self.pagePreparationTask = nil
            self.beginSlide(from: from, target: target, pages: pages, animated: animated,
                            revision: revision, session: session)
        }
    }

    private func beginSlide(from: Int, target: Int, pages: [LaunchpadRenderPage], animated: Bool,
                            revision: UInt64, session: UUID?) {
        guard transitionRevision == revision, presentation.id == session, pendingTarget == target else { return }
        pendingTarget = nil
        let startingOffset = deckMotion.translation
        let releaseVelocity = dragVelocity
        resetDragVelocity()
        if _deck.anchorPage != from || _deck.pages != pages {
            withoutAnimation { setDeckStructure(anchorPage: from, pages: pages, translation: startingOffset) }
        }
        let targetOffset = -CGFloat(target - from) * pageWidth
        if !animated || (from == target && abs(startingOffset) < 0.01) {
            finishSlide(target: target, revision: revision, session: session)
            return
        }
        let animation = UUID()
        activePageAnimation = animation
        setDeckMoving(true)
        let completion: () -> Void = { [weak self] in
            guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                  self.presentation.id == session else { return }
            self.activePageAnimation = nil
            self.finishSlide(target: target, revision: revision, session: session)
        }
        if let customAnimatePage {
            customAnimatePage({ [weak self] in
                guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                      self.presentation.id == session else { return }
                self.setDeckTranslation(targetOffset)
            }, completion)
        } else {
            springDriver.animate(
                from: startingOffset,
                to: targetOffset,
                initialVelocity: releaseVelocity,
                omega: 13.5,
                dampingRatio: 0.88,
                maxDuration: 0.65,
                onUpdate: { [weak self] value in
                    guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                          self.presentation.id == session else { return }
                    self.withoutAnimation { self.setDeckTranslation(value) }
                },
                onComplete: completion
            )
        }
    }

    private func finishSlide(target: Int, revision: UInt64, session: UUID?) {
        guard transitionRevision == revision, presentation.id == session else { return }
        let queued = pendingTarget
        let queuedAnimation = pendingAnimated
        withoutAnimation { mutatePageModel { $0.goToPage(target) } }
        rebuildRestingDeck()
        if let queued, queued != page {
            requestPage(queued, animated: queuedAnimation)
        } else if let replacement = deferredCatalog {
            deferredCatalog = nil
            applyCatalog(replacement)
        } else {
            warmCurrentPages()
        }
    }

    private func triggerEdgeBounce(direction: Int, session: UUID) {
        guard !isPageTransitioning, !filteredApps.isEmpty, direction != 0 else { return }
        let nudge = -CGFloat(direction) * min(max(pageWidth * 0.065, 56), 96)
        cancelBounce?()
        cancelBounce = nil
        springDriver.cancel()
        transitionRevision &+= 1
        let revision = transitionRevision
        let animation = UUID()
        activePageAnimation = animation
        setDeckMoving(true)
        let starting = deckMotion.translation
        if let customAnimatePage {
            customAnimatePage({ [weak self] in
                guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                      self.presentation.id == session else { return }
                self.setDeckTranslation(0)
            }) { [weak self] in
                guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                      self.presentation.id == session else { return }
                self.activePageAnimation = nil
                self.rebuildRestingDeck()
            }
            return
        }
        springDriver.animate(
            from: starting,
            to: nudge,
            initialVelocity: 0,
            omega: 26,
            dampingRatio: 1.0,
            maxDuration: 0.14,
            onUpdate: { [weak self] value in
                guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                      self.presentation.id == session else { return }
                self.withoutAnimation { self.setDeckTranslation(value) }
            },
            onComplete: { [weak self] in
                guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                      self.presentation.id == session else { return }
                self.springDriver.animate(
                    from: self.deckMotion.translation,
                    to: 0,
                    initialVelocity: 0,
                    omega: 14.5,
                    dampingRatio: 0.78,
                    maxDuration: 0.55,
                    onUpdate: { [weak self] value in
                        guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                              self.presentation.id == session else { return }
                        self.withoutAnimation { self.setDeckTranslation(value) }
                    },
                    onComplete: { [weak self] in
                        guard let self, self.activePageAnimation == animation, self.transitionRevision == revision,
                              self.presentation.id == session else { return }
                        self.activePageAnimation = nil
                        self.rebuildRestingDeck()
                    }
                )
            }
        )
    }

    private func invalidatePageTransition() {
        cancelBounce?()
        cancelBounce = nil
        springDriver.cancel()
        resetDragVelocity()
        transitionRevision &+= 1
        activePageAnimation = nil
        setDeckMoving(false)
        pendingTarget = nil
        deferredCatalog = nil
        queuedGesture = nil
        requestedPage = page
        pagePreparationTask?.cancel()
        pagePreparationTask = nil
        warmingTask?.cancel()
        warmingTask = nil
    }

    private func recordDragVelocity(offset: CGFloat, timestamp: TimeInterval) {
        if let lastTime = lastDragTimestamp {
            let dt = timestamp - lastTime
            if dt > 0.001 && dt < 0.25 {
                let instant = (offset - lastDragOffset) / CGFloat(dt)
                dragVelocity = dragVelocity * 0.45 + instant * 0.55
            } else if dt >= 0.25 {
                dragVelocity = 0
            }
        }
        lastDragTimestamp = timestamp
        lastDragOffset = offset
    }

    private func resetDragVelocity() {
        dragVelocity = 0
        lastDragTimestamp = nil
        lastDragOffset = 0
    }

    private func cancelScheduledSettle() {
        cancelSettle?()
        cancelSettle = nil
    }

    private func cancelPendingScroll() {
        cancelScheduledSettle()
        resetDragVelocity()
        queuedGesture = nil
        scrollPolicy.reset()
    }

    private static func scheduleOnMainQueue(_ delay: TimeInterval,
                                            work: @escaping @MainActor () -> Void) -> (() -> Void) {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}
