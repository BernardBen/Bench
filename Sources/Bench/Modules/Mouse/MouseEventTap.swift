import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import QuartzCore

/// Value snapshots keep event decisions testable without touching live preferences.
struct MouseEventConfiguration {
    var smoothEnabled = true
    var smoothDuration = 0.20
    var smoothStep = 1.0
    var horizontalSensitivity = 1.0
    var invertVertical = false
    var invertHorizontal = false
    var includeTrackpad = false
    var bypassModifiers = true
    var disabledApps: [String] = []
    var buttonActions: [String: String] = [:]
    var gestureActions: [String: String] = [:]
    var gestureButton: Int64 = 3

    static var current: MouseEventConfiguration {
        MouseEventConfiguration(
            smoothEnabled: Defaults.mouseSmoothEnabled,
            smoothDuration: Defaults.mouseSmoothDuration,
            smoothStep: Defaults.mouseSmoothStep,
            horizontalSensitivity: Defaults.mouseHorizontalSensitivity,
            invertVertical: Defaults.mouseInvertVertical,
            invertHorizontal: Defaults.mouseInvertHorizontal,
            includeTrackpad: Defaults.mouseIncludeTrackpad,
            bypassModifiers: Defaults.mouseBypassModifiers,
            disabledApps: Defaults.mouseDisabledApps,
            buttonActions: Defaults.mouseButtonActions,
            // Side-button drag gestures are disabled in live runtime to avoid browser gesture conflicts.
            gestureActions: [:],
            gestureButton: Defaults.mouseGestureButton
        )
    }
}

struct MouseScrollTarget: Equatable {
    var processID: Int32?
    var bundleIdentifier: String?

    @MainActor static var current: MouseScrollTarget {
        let app = NSWorkspace.shared.frontmostApplication
        return MouseScrollTarget(processID: app?.processIdentifier, bundleIdentifier: app?.bundleIdentifier)
    }
}

// MARK: - Dynamic scroll accelerator

/// Boosts consecutive rapid wheel ticks in the same direction (up to 4.5x) while
/// preserving exact 1.0x precision for slow, single-notch reading.
struct ScrollAccelerator {
    private var lastTime: CFTimeInterval = 0
    private var lastSignY: Int = 0
    private var lastSignX: Int = 0
    private var streak: Int = 0

    mutating func reset() {
        lastTime = 0
        lastSignY = 0
        lastSignX = 0
        streak = 0
    }

    mutating func multiplier(dx: Double, dy: Double, at now: CFTimeInterval) -> Double {
        let signY = dy > 0 ? 1 : (dy < 0 ? -1 : 0)
        let signX = dx > 0 ? 1 : (dx < 0 ? -1 : 0)
        let dt = lastTime > 0 ? now - lastTime : .infinity
        let sameDirection = (signY != 0 && signY == lastSignY) || (signX != 0 && signX == lastSignX)

        if sameDirection && dt >= 0 && dt <= 0.18 {
            streak = min(streak + 1, 14)
        } else {
            streak = 0
        }
        lastTime = now
        lastSignY = signY
        lastSignX = signX

        guard streak >= 2 else { return 1.0 }
        let streakProgress = Double(streak - 1) / 13.0
        let cadenceBoost = dt < 0.08 ? (0.08 - dt) / 0.08 * 0.9 : 0.0
        let boost = pow(streakProgress, 1.35) * 2.8 + cadenceBoost
        return min(1.0 + boost, 4.5)
    }
}

// MARK: - Smooth scroll engine

@MainActor
final class SmoothScrollEngine {
    private var targetX: Double = 0
    private var targetY: Double = 0
    private var residualX: Double = 0
    private var residualY: Double = 0
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var active = false
    private var phaseStarted = false
    private var location: CGPoint = .zero
    private let eventSink: (CGEvent) -> Void
    private let duration: () -> Double
    private let clock: () -> CFTimeInterval
    private let automaticallySchedulesTicks: Bool
    var shouldContinue: () -> Bool = { true }

    init(
        eventSink: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) },
        duration: @escaping () -> Double = { Defaults.mouseSmoothDuration },
        clock: @escaping () -> CFTimeInterval = { CACurrentMediaTime() },
        automaticallySchedulesTicks: Bool = true
    ) {
        self.eventSink = eventSink
        self.duration = duration
        self.clock = clock
        self.automaticallySchedulesTicks = automaticallySchedulesTicks
    }

    var isActive: Bool { active }

    func ingest(dx: Double, dy: Double, at location: CGPoint = .zero) {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        // A new anchor must not carry an old point's queued motion into it. This
        // bounds coordinate changes; it does not identify same-App windows.
        if active && self.location != location { cancel() }
        self.location = location
        targetX += dx
        targetY += dy
        // Avoid runaway queues if the user scrolls wildly.
        targetX = min(max(targetX, -4000), 4000)
        targetY = min(max(targetY, -4000), 4000)
        if !active {
            active = true
            phaseStarted = false
            lastTick = clock()
            if automaticallySchedulesTicks { startTimer() }
        }
    }

    /// Drop all queued motion, including fractional residuals. Do not post an ended
    /// event here: after disable/target changes even that would reach the wrong app.
    func cancel() {
        stopTimer()
        active = false
        phaseStarted = false
        targetX = 0
        targetY = 0
        residualX = 0
        residualY = 0
        lastTick = 0
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // Internal so isolated tests can advance the actual engine without a run loop.
    func tick() {
        guard active else { return }
        guard shouldContinue() else { cancel(); return }
        let now = clock()
        let dt = min(max(now - lastTick, 0.001), 0.05)
        lastTick = now

        let configuredDuration = duration()
        let tau = (configuredDuration.isFinite ? max(0.06, configuredDuration) : 0.20) / 2.6
        let factor = 1 - exp(-dt / tau)

        var stepX = targetX * factor
        var stepY = targetY * factor
        targetX -= stepX
        targetY -= stepY

        // Finish gracefully with a tiny tail.
        if abs(targetY) < 0.6 { stepY += targetY; targetY = 0 }
        if abs(targetX) < 0.6 { stepX += targetX; targetX = 0 }

        residualX += stepX
        residualY += stepY
        let emitX = residualX.rounded(.towardZero)
        let emitY = residualY.rounded(.towardZero)
        residualX -= emitX
        residualY -= emitY

        let finished = targetX == 0 && targetY == 0
        if emitX != 0 || emitY != 0 {
            post(dx: emitX, dy: emitY)
        }

        if finished { cancel() }
    }

    private func post(dx: Double, dy: Double) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(dy),
            wheel2: Int32(dx),
            wheel3: 0
        ) else { return }
        // In live runtime, never stamp a stale coordinate onto synthetic scroll events;
        // let them follow the current cursor position on `.cgSessionEventTap`.
        event.location = automaticallySchedulesTicks ? (CGEvent(source: nil)?.location ?? location) : location
        event.setIntegerValueField(.eventSourceUserData, value: MouseActionRunner.magic)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // Keep scrollPhase & momentumPhase at 0 so macOS treats this as a smooth
        // high-resolution mouse wheel instead of a two-finger trackpad touch
        // (avoiding AppKit rubber-band "jelly" overscroll).
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        phaseStarted = true
        eventSink(event)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

// MARK: - Event tap

@MainActor
final class MouseEventTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var consumedButtons: Set<Int64> = []
    private var gestureSession: GestureSession?
    private var scrollTarget: MouseScrollTarget?
    private var scrollAccelerator = ScrollAccelerator()
    private var processingSession: MouseRuntimeSession
    private let configuration: () -> MouseEventConfiguration
    private let currentTarget: @MainActor () -> MouseScrollTarget
    private let eventSink: (CGEvent) -> Void
    private let actionSink: (MouseAction) -> Void
    private let clock: () -> CFTimeInterval
    private let isSystemOverlayVisible: @MainActor () -> Bool
    private var lastOverlayCheckTime: CFTimeInterval = -1
    private var cachedOverlayVisible = false
    let engine: SmoothScrollEngine

    weak var module: MouseModule?

    init(
        configuration: @escaping () -> MouseEventConfiguration = { .current },
        currentTarget: @escaping @MainActor () -> MouseScrollTarget = { .current },
        eventSink: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) },
        actionSink: @escaping (MouseAction) -> Void = { MouseActionRunner.perform($0) },
        clock: @escaping () -> CFTimeInterval = { CACurrentMediaTime() },
        isSystemOverlayVisible: @escaping @MainActor () -> Bool = { MouseEventTap.liveSystemOverlayVisible() },
        automaticallySchedulesTicks: Bool = true,
        processingInitiallyActive: Bool = false
    ) {
        self.processingSession = MouseRuntimeSession(initiallyActive: processingInitiallyActive)
        self.configuration = configuration
        self.currentTarget = currentTarget
        self.eventSink = eventSink
        self.actionSink = actionSink
        self.clock = clock
        self.isSystemOverlayVisible = isSystemOverlayVisible
        self.engine = SmoothScrollEngine(
            eventSink: eventSink,
            duration: { configuration().smoothDuration },
            clock: clock,
            automaticallySchedulesTicks: automaticallySchedulesTicks
        )
        engine.shouldContinue = { [weak self] in
            guard let self, self.processingSession.isActive else { return false }
            let config = self.configuration()
            let target = self.currentTarget()
            return config.smoothEnabled && self.scrollTarget == target
                && !config.disabledApps.contains(target.bundleIdentifier ?? "")
        }
    }

    var isInstalled: Bool {
        guard let tap, source != nil else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    private struct GestureSession {
        let button: Int64
        let downEvent: CGEvent
        let startLocation: CGPoint
        let clickAction: MouseAction
        let actions: [String: String]
        var accX: Double = 0
        var accY: Double = 0
        var pendingAction: MouseAction?
    }

    func start() {
        guard !isInstalled else { return }
        if tap != nil { stop() } // Clean a disabled/invalid port before a checked retry.
        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue)

        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: benchEventTapCallback,
            userInfo: context
        ) else {
            self.tap = nil
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard isInstalled else { stop(); return }
        processingSession.start()
    }

    func stop() {
        // Revoke eligibility before cancelling work or tearing down system input.
        processingSession.stop()
        cancelSmoothScroll()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
        // A swallowed physical down cannot be restored here without synthetic
        // output. Once the tap is removed, its later native drag/up may pass
        // unmatched; do not retain capture or emit a compensating click on stop.
        consumedButtons.removeAll()
        gestureSession = nil
    }

    func cancelSmoothScroll() {
        engine.cancel()
        scrollAccelerator.reset()
        scrollTarget = nil
    }

    // Does not install a tap. Isolated tests opt into an active processing session.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let generation = processingSession.currentGeneration else {
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            cancelSmoothScroll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == MouseActionRunner.magic {
            return Unmanaged.passUnretained(event)
        }

        let config = configuration()
        switch type {
        case .scrollWheel:
            let target = currentTarget()
            if shouldSmooth(event, configuration: config, target: target) {
                if scrollTarget != target { cancelSmoothScroll() }
                scrollTarget = target
                handleScroll(event, configuration: config)
                return nil
            }
            // Native/bypassed scrolling must not interleave with an old smooth tail.
            cancelSmoothScroll()
        case .otherMouseDown:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            // Never replace an in-flight gesture with another button's session.
            if gestureSession?.button == button { return nil }
            if gestureSession == nil, isGestureButton(button, configuration: config),
               let downEvent = event.copy() {
                gestureSession = GestureSession(
                    button: button,
                    downEvent: downEvent,
                    startLocation: event.location,
                    clickAction: MouseActionResolver.action(forEventButton: button, in: config.buttonActions) ?? .none,
                    actions: config.gestureActions
                )
                return nil
            }
            if let action = MouseActionResolver.action(forEventButton: button, in: config.buttonActions), action != .none {
                consumedButtons.insert(button)
                actionSink(action)
                return nil
            }
        case .otherMouseDragged, .mouseMoved:
            if type == .mouseMoved && gestureSession == nil {
                return Unmanaged.passUnretained(event)
            }
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            if var session = gestureSession, (type == .mouseMoved || session.button == button) {
                let rawDX = Double(event.getIntegerValueField(.mouseEventDeltaX))
                let rawDY = Double(event.getIntegerValueField(.mouseEventDeltaY))
                if rawDX != 0 || rawDY != 0 {
                    session.accX += rawDX
                    session.accY += rawDY
                } else {
                    // Fallback to absolute cursor displacement when WindowServer omits delta fields.
                    let locDX = Double(event.location.x - session.startLocation.x)
                    let locDY = Double(event.location.y - session.startLocation.y)
                    if abs(locDX) > abs(session.accX) { session.accX = locDX }
                    if abs(locDY) > abs(session.accY) { session.accY = locDY }
                }
                if session.pendingAction == nil {
                    let threshold: Double = 30
                    if abs(session.accX) > threshold || abs(session.accY) > threshold {
                        let primaryDirection: MouseGestureDirection
                        if abs(session.accX) > abs(session.accY) {
                            primaryDirection = session.accX > 0 ? .right : .left
                        } else {
                            primaryDirection = session.accY > 0 ? .down : .up
                        }
                        let primaryAction = MouseActionResolver.action(for: primaryDirection, in: session.actions)
                        if primaryAction != .none {
                            session.pendingAction = primaryAction
                        } else {
                            // Allow diagonal tolerance: if the secondary axis crossed threshold
                            // and IS mapped (e.g. only up/down mapped), lock it instead of aborting.
                            let secondaryDirection: MouseGestureDirection
                            let secondaryDistance: Double
                            if abs(session.accX) > abs(session.accY) {
                                secondaryDirection = session.accY > 0 ? .down : .up
                                secondaryDistance = abs(session.accY)
                            } else {
                                secondaryDirection = session.accX > 0 ? .right : .left
                                secondaryDistance = abs(session.accX)
                            }
                            let secondaryAction = MouseActionResolver.action(for: secondaryDirection, in: session.actions)
                            if secondaryDistance > threshold && secondaryAction != .none {
                                session.pendingAction = secondaryAction
                            } else if type == .otherMouseDragged {
                                // Strictly unmapped drag on an explicit drag event: restore native stream.
                                gestureSession = nil
                                replayNative(session.downEvent, generation: generation)
                                replayNative(event, generation: generation)
                                return nil
                            }
                        }
                    }
                }
                // Never restore capture into a stopped or restarted session.
                guard processingSession.accepts(generation) else { return nil }
                gestureSession = session
                return type == .mouseMoved ? Unmanaged.passUnretained(event) : nil
            }
            if type == .otherMouseDragged && consumedButtons.contains(button) { return nil }
        case .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            if let session = gestureSession, session.button == button {
                // Clear before invoking any sink: it may synchronously stop the
                // runtime, and no pending action may survive or fire twice.
                gestureSession = nil
                guard processingSession.accepts(generation) else { return nil }
                if let action = session.pendingAction {
                    actionSink(action)
                } else if session.clickAction == .none {
                    replayNative(session.downEvent, generation: generation)
                    replayNative(event, generation: generation)
                } else {
                    actionSink(session.clickAction)
                }
                return nil
            }
            if consumedButtons.contains(button) {
                consumedButtons.remove(button)
                return nil
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    private func replayNative(_ original: CGEvent, generation: UInt64) {
        guard processingSession.accepts(generation), let event = original.copy() else { return }
        event.setIntegerValueField(.eventSourceUserData, value: MouseActionRunner.magic)
        eventSink(event)
    }

    // MARK: Scroll

    private func shouldSmooth(_ event: CGEvent, configuration config: MouseEventConfiguration, target: MouseScrollTarget) -> Bool {
        guard config.smoothEnabled else { return false }
        if target.bundleIdentifier == "com.apple.dock" { return false }
        if let app = target.bundleIdentifier, config.disabledApps.contains(app) { return false }
        // Let Bench's full-screen Launchpad and macOS System Launchpad / Mission Control
        // handle discrete wheel notches natively for crisp 1-notch = 1-page transitions.
        if checkSystemOverlayVisible() {
            return false
        }
        if config.bypassModifiers {
            let flags = event.flags
            if flags.contains(.maskCommand) || flags.contains(.maskAlternate) || flags.contains(.maskControl) {
                return false
            }
        }
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        if momentum != 0 { return false }
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) == 1
        if continuous && !config.includeTrackpad { return false }
        return true
    }

    private func handleScroll(_ event: CGEvent, configuration config: MouseEventConfiguration) {
        var dy = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        var dx = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        if dy == 0 {
            dy = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)) * 12
        }
        if dx == 0 {
            dx = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)) * 12
        }
        guard dy != 0 || dx != 0 else { return }

        if config.invertVertical { dy = -dy }
        if config.invertHorizontal { dx = -dx }
        let accel = scrollAccelerator.multiplier(dx: dx, dy: dy, at: clock())
        dy *= config.smoothStep * accel
        dx *= config.smoothStep * config.horizontalSensitivity * accel
        engine.ingest(dx: dx, dy: dy, at: event.location)
    }

    private func checkSystemOverlayVisible() -> Bool {
        let now = clock()
        if lastOverlayCheckTime >= 0 && now - lastOverlayCheckTime < 0.15 {
            return cachedOverlayVisible
        }
        lastOverlayCheckTime = now
        cachedOverlayVisible = isSystemOverlayVisible()
        return cachedOverlayVisible
    }

    /// Detects Bench's own Launchpad overlay or macOS System Launchpad / Mission Control
    /// (`com.apple.dock` full-screen overlay window at layer > 0) without requiring Screen Recording.
    @MainActor
    private static func liveSystemOverlayVisible() -> Bool {
        if NSApp.windows.contains(where: { $0.isVisible && $0.level.rawValue >= NSWindow.Level.statusBar.rawValue }) {
            return true
        }
        guard let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else {
            return false
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32, ownerPID == dockPID else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer > 0 else { continue }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let width = (bounds["Width"] as? NSNumber)?.doubleValue,
               let height = (bounds["Height"] as? NSNumber)?.doubleValue,
               width >= 600 && height >= 400 {
                return true
            }
        }
        return false
    }

    // MARK: Buttons

    private func isGestureButton(_ button: Int64, configuration config: MouseEventConfiguration) -> Bool {
        // Only supported auxiliary buttons are eligible; never broaden global capture.
        guard MouseButtonID.from(eventButton: button) != nil, button == config.gestureButton else { return false }
        return MouseGestureDirection.allCases.contains {
            MouseActionResolver.action(for: $0, in: config.gestureActions) != .none
        }
    }
}

private func benchEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MouseEventTap>.fromOpaque(refcon).takeUnretainedValue()
    return MainActor.assumeIsolated {
        tap.handle(type: type, event: event)
    }
}
