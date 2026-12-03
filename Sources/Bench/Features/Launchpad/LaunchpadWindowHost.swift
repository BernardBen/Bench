import AppKit
import SwiftUI

/// Values handed to the controller after checking the owning window. No global
/// input capture is required; other Bench windows retain their native events.
struct LaunchpadWindowInput {
    let kind: LaunchpadInputKind
    let windowNumber: Int
    let pointInContent: CGPoint
    let contentBounds: CGRect
    let isFlipped: Bool
    var scrollDelta: CGFloat = 0
    var scrollSample: LaunchpadScrollSample? = nil
    var hasMarkedText: Bool = false
    var hasEditingModifiers: Bool = false
}

@MainActor
protocol LaunchpadPresenting: AnyObject {
    func show(controller: LaunchpadController, session: UUID,
              onReady: (Int) -> Void,
              onInput: @escaping (LaunchpadWindowInput) -> Bool,
              onDeactivate: @escaping () -> Void) -> Bool
    func hide(animated: Bool, completion: @escaping () -> Void)
    func closeImmediately()
    func updatePageCount(_ count: Int)
}

extension LaunchpadPresenting {
    func updatePageCount(_ count: Int) {}
}

/// Accepted B presentation: one managed overlay in the current Space. Activation
/// and previous-application restoration belong to the caller, never this host.
@MainActor
final class LaunchpadWindowHost: LaunchpadPresenting {
    private var window: LaunchpadWindow?
    private var inputMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var activeSpaceObserver: NSObjectProtocol?
    private var sessionID: UUID?
    private var savedPresentation: NSApplication.PresentationOptions?
    private var presentationObservationTask: Task<Void, Never>?
    private var displayFrames: [String] = []
    private var indicatorMouseSequence = false
    private var mouseDragOrigin: NSPoint?
    private var mouseDragLastX: CGFloat = 0
    private var mouseDragActive = false
    private var mouseDragStartedOnBlank = false
    private var pendingBlankMouseDown: LaunchpadWindowInput?
    private var pendingItemDrag: (item: LaunchpadGridItem, sourceFolderID: String?)?
    private var itemDragActive = false
    private var departed = false
    private weak var controller: LaunchpadController?

    func show(controller: LaunchpadController, session: UUID,
              onReady: (Int) -> Void,
              onInput: @escaping (LaunchpadWindowInput) -> Bool,
              onDeactivate: @escaping () -> Void) -> Bool {
        closeImmediately()
        // The app coordinator's activation barrier precedes this synchronous API.
        guard NSApp.isActive else {
            LaunchpadMenuTrace.record("host.showSkipped", session: session,
                                      fields: ["reason": "applicationInactive"])
            return false
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return false }
        self.controller = controller
        sessionID = session
        departed = false
        indicatorMouseSequence = false
        mouseDragOrigin = nil
        mouseDragLastX = 0
        mouseDragActive = false
        mouseDragStartedOnBlank = false
        pendingBlankMouseDown = nil
        pendingItemDrag = nil
        itemDragActive = false
        displayFrames = Self.currentDisplayFrames()

        let main = LaunchpadWindow(contentRect: screen.frame, styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        main.identifier = NSUserInterfaceItemIdentifier("BenchLaunchpad")
        main.isOpaque = true
        main.backgroundColor = .black
        main.hasShadow = false
        main.level = LaunchpadSystemUIPolicy.inspectionWindowLevel(
            arguments: ProcessInfo.processInfo.arguments, isPreview: RuntimeConfiguration.isPreview,
            isInspection: PreviewLaunchpadMenuInspection.isRequested) ?? LaunchpadSystemUIPolicy.windowLevel
        main.collectionBehavior = LaunchpadSpacePolicy.mainWindowBehavior
        main.tabbingMode = .disallowed
        main.isReleasedWhenClosed = false
        window = main
        // Bind the controller's event identity synchronously, before mounting UI.
        onReady(main.windowNumber)
        guard sessionID == session, window === main else { return false }
        controller.updateSafeArea(LaunchpadSafeArea(screen: screen.frame, visible: screen.visibleFrame), session: session)
        controller.updatePageWidth(screen.frame.width)
        main.contentView = NSHostingView(rootView: LaunchpadWindowRootView(controller: controller, session: session))
        main.setFrame(screen.frame, display: false)

        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        ) { [weak self, weak main] event in
            guard let self, let main, self.sessionID == session,
                  self.window === main, event.window === main,
                  let content = main.contentView else { return event }
            let pointInContent = content.convert(event.locationInWindow, from: nil)
            let topLeftPoint = CGPoint(
                x: pointInContent.x - content.bounds.minX,
                y: content.isFlipped ? pointInContent.y - content.bounds.minY
                    : content.bounds.maxY - pointInContent.y
            )
            let currentLayout = LaunchpadLayout(
                size: content.bounds.size,
                bottomDockInset: self.controller?.safeArea.bottom ?? 0,
                leftInset: self.controller?.safeArea.left ?? 0,
                rightInset: self.controller?.safeArea.right ?? 0
            )

            if event.type == .leftMouseDragged {
                // 1. Icon / folder drag takes priority when press started on an icon.
                if let candidate = self.pendingItemDrag, let origin = self.mouseDragOrigin {
                    let current = event.locationInWindow
                    if !self.itemDragActive {
                        let dist = hypot(current.x - origin.x, current.y - origin.y)
                        if dist >= 6 {
                            self.itemDragActive = true
                            self.controller?.beginItemDrag(
                                item: candidate.item,
                                sourceFolderID: candidate.sourceFolderID,
                                at: topLeftPoint
                            )
                            self.controller?.updateItemDrag(to: topLeftPoint, layout: currentLayout)
                            return nil
                        }
                        return event
                    }
                    self.controller?.updateItemDrag(to: topLeftPoint, layout: currentLayout)
                    return nil
                }

                // 2. Blank-space horizontal drag = 1:1 page drag & edge rubber-band.
                guard self.mouseDragStartedOnBlank, let origin = self.mouseDragOrigin else { return event }
                let current = event.locationInWindow
                if !self.mouseDragActive {
                    let totalDX = current.x - origin.x
                    let totalDY = current.y - origin.y
                    if abs(totalDX) >= 6 && abs(totalDX) > abs(totalDY) {
                        self.mouseDragActive = true
                        self.pendingBlankMouseDown = nil
                        self.mouseDragLastX = current.x
                        let sample = LaunchpadScrollSample(
                            delta: -totalDX,
                            isPrecise: true,
                            phase: .began,
                            momentum: false,
                            timestamp: event.timestamp
                        )
                        let dragInput = LaunchpadWindowInput(
                            kind: .scroll,
                            windowNumber: main.windowNumber,
                            pointInContent: pointInContent,
                            contentBounds: content.bounds,
                            isFlipped: content.isFlipped,
                            scrollDelta: -totalDX,
                            scrollSample: sample
                        )
                        _ = onInput(dragInput)
                        return nil
                    }
                    return nil
                }

                let dx = current.x - self.mouseDragLastX
                self.mouseDragLastX = current.x
                let sample = LaunchpadScrollSample(
                    delta: -dx,
                    isPrecise: true,
                    phase: .changed,
                    momentum: false,
                    timestamp: event.timestamp
                )
                let dragInput = LaunchpadWindowInput(
                    kind: .scroll,
                    windowNumber: main.windowNumber,
                    pointInContent: pointInContent,
                    contentBounds: content.bounds,
                    isFlipped: content.isFlipped,
                    scrollDelta: -dx,
                    scrollSample: sample
                )
                _ = onInput(dragInput)
                return nil
            }

            if event.type == .leftMouseUp {
                if self.itemDragActive {
                    self.itemDragActive = false
                    self.pendingItemDrag = nil
                    self.mouseDragOrigin = nil
                    self.mouseDragStartedOnBlank = false
                    self.pendingBlankMouseDown = nil
                    self.controller?.endItemDrag(at: topLeftPoint, layout: currentLayout)
                    return nil
                }
                self.pendingItemDrag = nil
                if self.mouseDragActive {
                    self.mouseDragActive = false
                    self.mouseDragOrigin = nil
                    self.mouseDragStartedOnBlank = false
                    self.pendingBlankMouseDown = nil
                    let sample = LaunchpadScrollSample(
                        delta: 0,
                        isPrecise: true,
                        phase: .ended,
                        momentum: false,
                        timestamp: event.timestamp
                    )
                    let endInput = LaunchpadWindowInput(
                        kind: .scroll,
                        windowNumber: main.windowNumber,
                        pointInContent: pointInContent,
                        contentBounds: content.bounds,
                        isFlipped: content.isFlipped,
                        scrollDelta: 0,
                        scrollSample: sample
                    )
                    _ = onInput(endInput)
                    return nil
                }
                if let pendingDown = self.pendingBlankMouseDown {
                    self.mouseDragOrigin = nil
                    self.mouseDragStartedOnBlank = false
                    self.pendingBlankMouseDown = nil
                    _ = onInput(pendingDown)
                    let upInput = LaunchpadWindowInput(
                        kind: .leftMouseUp,
                        windowNumber: main.windowNumber,
                        pointInContent: pointInContent,
                        contentBounds: content.bounds,
                        isFlipped: content.isFlipped
                    )
                    _ = onInput(upInput)
                    return nil
                }
                self.mouseDragOrigin = nil
                self.mouseDragStartedOnBlank = false
            }

            let kind: LaunchpadInputKind
            switch event.type {
            case .keyDown: kind = .keyDown(keyCode: event.keyCode)
            case .leftMouseDown: kind = .leftMouseDown
            case .leftMouseUp: kind = .leftMouseUp
            case .scrollWheel: kind = .scroll
            default: return event
            }
            var delta: CGFloat = 0
            if event.type == .scrollWheel {
                delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                    ? event.scrollingDeltaX : event.scrollingDeltaY
            }
            if event.type == .leftMouseDown || event.type == .leftMouseUp {
                // The dots now live inside the main window, outside the grid's
                // hit preferences. Keep their whole click sequence native.
                if event.type == .leftMouseUp, self.indicatorMouseSequence {
                    self.indicatorMouseSequence = false
                    return event
                }
                if event.type == .leftMouseDown {
                    self.indicatorMouseSequence = false
                    self.mouseDragOrigin = nil
                    self.mouseDragActive = false
                    self.mouseDragStartedOnBlank = false
                    self.pendingBlankMouseDown = nil
                    self.pendingItemDrag = nil
                    self.itemDragActive = false
                }
                if self.controller?.openFolderID != nil {
                    if event.type == .leftMouseDown,
                       let hit = self.controller?.folderAppAt(topLeftPoint: topLeftPoint, layout: currentLayout) {
                        self.mouseDragOrigin = event.locationInWindow
                        self.pendingItemDrag = (.app(hit.app), hit.folderID)
                    }
                    return event
                }
                if currentLayout.indicatorFrame(pageCount: self.controller?.pageCount ?? 1).contains(topLeftPoint) {
                    if event.type == .leftMouseDown { self.indicatorMouseSequence = true }
                    return event
                }
                if event.type == .leftMouseDown, currentLayout.searchFrame.contains(topLeftPoint) {
                    return event
                }
                var hit = content.hitTest(pointInContent)
                while let view = hit {
                    if view is NSScroller { return event }
                    hit = view.superview
                }
            }
            let input = LaunchpadWindowInput(
                kind: kind, windowNumber: main.windowNumber,
                pointInContent: pointInContent,
                contentBounds: content.bounds, isFlipped: content.isFlipped,
                scrollDelta: event.type == .scrollWheel ? delta : 0,
                scrollSample: event.type == .scrollWheel ? Self.scrollSample(event, delta: delta) : nil,
                hasMarkedText: (main.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false,
                hasEditingModifiers: !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty)

            if event.type == .leftMouseDown {
                if let itemHit = self.controller?.itemAt(topLeftPoint: topLeftPoint, layout: currentLayout) {
                    self.mouseDragOrigin = event.locationInWindow
                    self.pendingItemDrag = (itemHit.item, nil)
                    return event
                }
                let isBlank = self.controller?.isPointInBlankSpace(
                    pointInContent: pointInContent,
                    contentBounds: content.bounds,
                    isFlipped: content.isFlipped
                ) ?? false
                self.mouseDragOrigin = event.locationInWindow
                self.mouseDragLastX = event.locationInWindow.x
                self.mouseDragStartedOnBlank = isBlank
                if isBlank {
                    self.pendingBlankMouseDown = input
                    return nil
                }
                return event
            }
            return onInput(input) ? nil : event
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: NSApp, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main, self.sessionID == session, self.window === main else { return }
                LaunchpadMenuTrace.record("host.didBecomeActive", session: session)
                self.applyPresentation(session: session, window: main)
            }
        })
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: main, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main, self.sessionID == session, self.window === main else { return }
                LaunchpadMenuTrace.record("host.didBecomeKey", session: session)
                self.applyPresentation(session: session, window: main)
            }
        })
        observers.append(center.addObserver(
            forName: NSWindow.didResignKeyNotification, object: main, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main, self.sessionID == session, self.window === main else { return }
                LaunchpadMenuTrace.record("host.didResignKey", session: session)
                self.restorePresentation(session: session)
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main else { return }
                self.navigationAway("host.didResignActive", session: session, window: main, onDeactivate: onDeactivate)
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main, self.sessionID == session, self.window === main,
                      self.displayFrames != Self.currentDisplayFrames() else { return }
                // Ignore visibleFrame-only changes caused by hiding system UI.
                // A real display/topology change dismisses the accepted overlay.
                self.navigationAway("host.displayChanged", session: session, window: main, onDeactivate: onDeactivate)
            }
        })
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self, weak main] _ in
            MainActor.assumeIsolated {
                guard let self, let main, self.sessionID == session, self.window === main else { return }
                let onActiveSpace = main.isOnActiveSpace
                LaunchpadMenuTrace.record(
                    "host.activeSpaceChanged",
                    session: session,
                    fields: ["windowOnActiveSpace": String(onActiveSpace)]
                )
                if LaunchpadSpacePolicy.shouldDismiss(windowIsOnActiveSpace: onActiveSpace) {
                    self.navigationAway("host.spaceDeparted", session: session, window: main, onDeactivate: onDeactivate)
                }
            }
        }
        main.makeKeyAndOrderFront(nil)
        guard sessionID == session, window === main else { return false }
        guard NSApp.isActive, main.isKeyWindow else {
            LaunchpadMenuTrace.record("host.showFailed", session: session,
                                      fields: ["reason": "activeKeyRequired"])
            closeImmediately()
            return false
        }
        applyPresentation(session: session, window: main)
        LaunchpadMenuTrace.record("host.initialReady", session: session)
        return true
    }

    private func applyPresentation(session: UUID, window: NSWindow) {
        guard sessionID == session, self.window === window, !departed,
              NSApp.isActive, window.isKeyWindow, savedPresentation == nil else { return }
        savedPresentation = NSApp.presentationOptions
        NSApp.presentationOptions = LaunchpadSystemUIPolicy.presentationOptions
        LaunchpadMenuTrace.record("overlay.ready", session: session, fields: [
            "active": String(NSApp.isActive), "key": String(window.isKeyWindow),
            "options": String(NSApp.presentationOptions.rawValue)
        ])
        observePresentation(session: session, window: window)
    }

    /// Opt-in, bounded observations only. Never reapply options or steal focus.
    private func observePresentation(session: UUID, window: NSWindow) {
        presentationObservationTask?.cancel()
        guard LaunchpadMenuTrace.isEnabled else { return }
        presentationObservationTask = Task { @MainActor [weak self, weak window] in
            for (delay, elapsed) in [(0.25, "0.25"), (0.75, "1"), (2.0, "3"), (5.0, "8")] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, let self, let window,
                      self.sessionID == session, self.window === window,
                      !self.departed, self.savedPresentation != nil else { return }
                LaunchpadMenuTrace.record("host.presentation.observed", session: session,
                                          fields: ["elapsedSeconds": elapsed])
            }
        }
    }

    private func restorePresentation(session: UUID?) {
        presentationObservationTask?.cancel()
        presentationObservationTask = nil
        guard let original = savedPresentation else { return }
        savedPresentation = nil
        LaunchpadMenuTrace.record("host.presentation.restore.before", session: session,
                                  fields: ["options": String(original.rawValue)])
        NSApp.presentationOptions = original
        LaunchpadMenuTrace.record("host.presentation.restore.after", session: session)
    }

    private func navigationAway(_ event: String, session: UUID, window: NSWindow,
                                onDeactivate: () -> Void) {
        guard sessionID == session, self.window === window, !departed else { return }
        departed = true
        LaunchpadMenuTrace.record(event, session: session)
        restorePresentation(session: session)
        // Let the controller register its non-restoring dismissal first. A stale
        // or no-op callback must still withdraw this host's old presentation.
        onDeactivate()
        if sessionID == session, self.window === window { closeImmediately() }
    }

    private static func scrollSample(_ event: NSEvent, delta: CGFloat) -> LaunchpadScrollSample {
        let phase: LaunchpadScrollSample.Phase
        if event.phase.contains(.cancelled) { phase = .cancelled }
        else if event.phase.contains(.ended) { phase = .ended }
        else if event.phase.contains(.began) { phase = .began }
        else if event.phase.contains(.changed) || event.phase.contains(.stationary) { phase = .changed }
        else { phase = .none }
        return LaunchpadScrollSample(delta: delta, isPrecise: event.hasPreciseScrollingDeltas,
                                     phase: phase, momentum: !event.momentumPhase.isEmpty,
                                     timestamp: event.timestamp,
                                     isBenchSynthetic: event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MouseActionRunner.magic)
    }

    private static func currentDisplayFrames() -> [String] {
        NSScreen.screens.map {
            "\($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] ?? "unknown"):\(NSStringFromRect($0.frame))"
        }.sorted()
    }

    func updatePageCount(_ count: Int) {
        // The observed root lays out its in-content indicator, as in accepted B.
    }

    func hide(animated: Bool, completion: @escaping () -> Void) {
        LaunchpadMenuTrace.record("host.hide", session: sessionID)
        // B has no native-fullscreen exit barrier or deferred fade. Cleanup is
        // synchronous before cancellation restoration or selected-app handoff.
        closeImmediately()
        completion()
    }

    func closeImmediately() {
        let closingSession = sessionID
        if closingSession != nil { LaunchpadMenuTrace.record("host.closeImmediately", session: closingSession) }
        sessionID = nil
        departed = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let activeSpaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver) }
        activeSpaceObserver = nil
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
        restorePresentation(session: closingSession)
        let closing = window
        window = nil
        closing?.orderOut(nil)
        closing?.contentView = nil
        closing?.close()
        controller = nil
        displayFrames = []
        indicatorMouseSequence = false
        mouseDragOrigin = nil
        mouseDragLastX = 0
        mouseDragActive = false
        mouseDragStartedOnBlank = false
        pendingBlankMouseDown = nil
        pendingItemDrag = nil
        itemDragActive = false
        if closingSession != nil { LaunchpadMenuTrace.record("host.closed", session: closingSession) }
    }
}

private final class LaunchpadWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Exact accepted B composition; the shared grid, search and layout stay intact.
private struct LaunchpadWindowRootView: View {
    @ObservedObject var controller: LaunchpadController
    let session: UUID

    var body: some View {
        GeometryReader { proxy in
            let safe = controller.safeArea
            let layout = LaunchpadLayout(size: proxy.size, bottomDockInset: safe.bottom,
                                         leftInset: safe.left, rightInset: safe.right)
            let dots = layout.indicatorFrame(pageCount: controller.pageCount)
            ZStack(alignment: .topLeading) {
                LaunchpadView(controller: controller, session: session)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                LaunchpadPageIndicator(controller: controller)
                    .position(x: dots.midX, y: dots.midY)
            }
        }
        .ignoresSafeArea()
    }
}
