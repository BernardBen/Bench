import Testing
import CoreGraphics
@testable import Bench

/// No live Defaults, NSWorkspace lookup, timer, event tap, or event posting.
@MainActor
private final class MouseTapFixture {
    var configuration = MouseEventConfiguration()
    var target = MouseScrollTarget(processID: 123, bundleIdentifier: "test.first")
    var time: Double = 1
    var systemOverlayVisible = false
    var events: [CGEvent] = []
    var actions: [MouseAction] = []
    var didEmitEvent: (() -> Void)?
    var didEmitAction: (() -> Void)?
    let processingInitiallyActive: Bool
    lazy var tap = MouseEventTap(
        configuration: { [unowned self] in self.configuration },
        currentTarget: { [unowned self] in self.target },
        eventSink: { [unowned self] in
            self.events.append($0)
            self.didEmitEvent?()
        },
        actionSink: { [unowned self] in
            self.actions.append($0)
            self.didEmitAction?()
        },
        clock: { [unowned self] in self.time },
        isSystemOverlayVisible: { [unowned self] in self.systemOverlayVisible },
        automaticallySchedulesTicks: false,
        processingInitiallyActive: processingInitiallyActive
    )

    init(processingInitiallyActive: Bool = true) {
        self.processingInitiallyActive = processingInitiallyActive
    }

    func mouse(_ type: CGEventType, button: Int64 = 3, dx: Int64 = 0, dy: Int64 = 0) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: CGPoint(x: 120, y: 240), mouseButton: .center)!
        // A nil CGEvent source can inherit desktop modifier state. Tests opt
        // into modifiers explicitly instead of depending on physical keys.
        event.flags = []
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        event.setIntegerValueField(.mouseEventDeltaX, value: dx)
        event.setIntegerValueField(.mouseEventDeltaY, value: dy)
        return event
    }

    func scroll() -> CGEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                            wheel1: 10, wheel2: 0, wheel3: 0)!
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        event.location = CGPoint(x: 120, y: 240)
        return event
    }

    @discardableResult
    func send(_ event: CGEvent) -> Bool {
        tap.handle(type: event.type, event: event) == nil
    }

    func tick() {
        time += 1.0 / 120.0
        tap.engine.tick()
    }
}

struct MouseEventTapTests {
    @MainActor
    @Test
    func testProductionDefaultDoesNotProcessBeforeStart() async {
        let fixture = MouseTapFixture(processingInitiallyActive: false)
        fixture.configuration.buttonActions = ["back": "copy"]
        fixture.configuration.gestureActions = ["up": "paste"]
        let tap = MouseEventTap(
            configuration: { fixture.configuration },
            currentTarget: { fixture.target },
            eventSink: { fixture.events.append($0) },
            actionSink: { fixture.actions.append($0) },
            automaticallySchedulesTicks: false
        )
        for input in [fixture.scroll(), fixture.mouse(.otherMouseDown),
                      fixture.mouse(.otherMouseDragged, dy: -50), fixture.mouse(.otherMouseUp)] {
            #expect(tap.handle(type: input.type, event: input)?.takeUnretainedValue() === input)
        }
        tap.engine.tick()
        #expect(fixture.events.isEmpty)
        #expect(fixture.actions.isEmpty)
        #expect(!tap.engine.isActive)
        #expect(!tap.isInstalled)
    }

    @MainActor
    @Test
    func testAbsentMappingsPassNativeDownDragAndUp() async {
        let fixture = MouseTapFixture()
        for button in MouseButtonID.allCases {
            for type in [CGEventType.otherMouseDown, .otherMouseDragged, .otherMouseUp] {
                let event = fixture.mouse(type, button: button.eventButton, dx: 50)
                let result = fixture.tap.handle(type: type, event: event)
                #expect(result?.takeUnretainedValue() === event)
            }
        }
        #expect(fixture.events.isEmpty)
        #expect(fixture.actions.isEmpty)
        #expect(!fixture.tap.isInstalled)
    }

    @MainActor
    @Test
    func testExplicitMappedClickConsumesOnlyItsOwnButtonStream() async {
        let fixture = MouseTapFixture()
        fixture.configuration.buttonActions = ["back": "spaceLeft", "forward": "spaceRight"]
        #expect(fixture.send(fixture.mouse(.otherMouseDown)))
        #expect(fixture.send(fixture.mouse(.otherMouseDragged)))
        #expect(!fixture.send(fixture.mouse(.otherMouseDragged, button: 2)))
        #expect(!fixture.send(fixture.mouse(.otherMouseUp, button: 2)))
        #expect(fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.send(fixture.mouse(.otherMouseDown, button: 4)))
        #expect(fixture.send(fixture.mouse(.otherMouseUp, button: 4)))
        #expect(fixture.actions == [.spaceLeft, .spaceRight])
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testStopCancelsPendingOutputsAndRejectsNewInput() async throws {
        let fixture = MouseTapFixture()
        #expect(fixture.send(fixture.scroll()))
        #expect(fixture.tap.engine.isActive)
        fixture.tick()
        #expect(!fixture.events.isEmpty)
        let count = fixture.events.count
        fixture.tap.stop()
        fixture.tap.stop() // Teardown is idempotent and never emits an ended event.
        #expect(!fixture.tap.engine.isActive)
        #expect(!fixture.send(fixture.scroll()))
        for _ in 0..<20 { fixture.tick() }
        #expect(fixture.events.count == count)
        #expect(fixture.actions.isEmpty)
        #expect(!fixture.tap.isInstalled)

        // A fresh isolated processing session does not revive the stopped one.
        let fresh = MouseTapFixture()
        let input = fresh.scroll()
        input.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -40)
        #expect(fresh.send(input))
        fresh.tick()
        try #require(fresh.events.count == 1)
        #expect(fresh.events[0].getIntegerValueField(.scrollWheelEventScrollPhase) == 0)
        #expect(fresh.events[0].getDoubleValueField(.scrollWheelEventPointDeltaAxis1) < 0)
        #expect(fresh.events[0].getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == fresh.events[0].getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
        #expect(fixture.events.count == count)
    }

    @MainActor
    @Test
    func testStopBeforeFirstTickPostsNothing() async {
        let fixture = MouseTapFixture()
        fixture.send(fixture.scroll())
        fixture.tap.stop()
        fixture.tick()
        #expect(fixture.events.isEmpty)
        #expect(!fixture.tap.engine.isActive)
    }

    @MainActor
    @Test
    func testHeldButtonStopEmitsNothingAndPassesUnpairedNativeRemainder() async {
        // This deliberately documents the no-output stop boundary, not a claim
        // that an invalidated tap can still swallow a later physical release.
        for kind in 0..<3 {
            let fixture = MouseTapFixture()
            if kind == 0 { fixture.configuration.buttonActions = ["back": "copy"] }
            else { fixture.configuration.gestureActions = ["up": "copy"] }
            #expect(fixture.send(fixture.mouse(.otherMouseDown)))
            if kind == 2 { #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: -50))) }
            let actionCount = fixture.actions.count
            fixture.tap.stop()
            for type in [CGEventType.otherMouseDragged, .otherMouseUp, .otherMouseDown] {
                let input = fixture.mouse(type, dy: -50)
                #expect(fixture.tap.handle(type: type, event: input)?.takeUnretainedValue() === input)
            }
            for type in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
                #expect(fixture.tap.handle(type: type, event: fixture.scroll()) != nil)
            }
            #expect(!fixture.send(fixture.scroll()))
            fixture.tick()
            #expect(fixture.events.isEmpty)
            #expect(fixture.actions.count == actionCount)
            #expect(!fixture.tap.engine.isActive)
            #expect(!fixture.tap.isInstalled)
        }
    }

    @MainActor
    @Test
    func testSameAppAnchorChangeDropsOldMotionBeforeIngest() async {
        let fixture = MouseTapFixture()
        let old = fixture.scroll()
        old.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 1000)
        #expect(fixture.send(old))
        fixture.tick()
        let count = fixture.events.count
        let fresh = fixture.scroll()
        fresh.location = CGPoint(x: 500, y: 240)
        fresh.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -40)
        #expect(fixture.send(fresh))
        fixture.tick()
        #expect(fixture.events.count == count + 1)
        #expect(fixture.events.last?.location == fresh.location)
        #expect(fixture.events.last?.getIntegerValueField(.scrollWheelEventScrollPhase) == 0)
        #expect(fixture.events.last!.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) < 0)
    }

    @MainActor
    @Test
    func testReentrantStopDuringReplayDoesNotEmitSecondEvent() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        fixture.didEmitEvent = { [unowned fixture] in fixture.tap.stop() }
        fixture.send(fixture.mouse(.otherMouseDown))
        fixture.send(fixture.mouse(.otherMouseUp))
        #expect(fixture.events.map(\.type) == [.otherMouseDown])
        #expect(fixture.actions.isEmpty)
        #expect(!fixture.send(fixture.mouse(.otherMouseUp)))
    }

    @Test
    func testRuntimeGenerationRejectsStoppedAndEarlierSessionWork() {
        var runtime = MouseRuntimeSession()
        #expect(runtime.currentGeneration == nil)
        let first = runtime.start()
        #expect(runtime.accepts(first))
        runtime.stop()
        #expect(!runtime.accepts(first))
        #expect(runtime.currentGeneration == nil)
        let second = runtime.start()
        #expect(!runtime.accepts(first))
        #expect(runtime.accepts(second))
        runtime.stop()
        runtime.stop()
        #expect(!runtime.accepts(second))
    }

    @MainActor
    @Test
    func testDisablingSmoothCancelsWithoutAnotherInputEvent() async {
        let fixture = MouseTapFixture()
        fixture.send(fixture.scroll())
        fixture.configuration.smoothEnabled = false
        fixture.tick()
        #expect(fixture.events.isEmpty)
        #expect(!fixture.tap.engine.isActive)
        #expect(!fixture.send(fixture.scroll()))
    }

    @MainActor
    @Test
    func testExceptionAndFrontmostAppChangesCancelBeforeNextOutput() async {
        let excepted = MouseTapFixture()
        excepted.send(excepted.scroll())
        excepted.configuration.disabledApps = ["test.first"]
        excepted.tick()
        #expect(excepted.events.isEmpty)
        #expect(!excepted.tap.engine.isActive)

        let switched = MouseTapFixture()
        switched.send(switched.scroll())
        switched.target = MouseScrollTarget(processID: 456, bundleIdentifier: "test.second")
        switched.tick()
        #expect(switched.events.isEmpty)
        #expect(!switched.tap.engine.isActive)

        let restarted = MouseTapFixture()
        restarted.send(restarted.scroll())
        restarted.target.processID = 789 // Same bundle, different process is also a new target.
        restarted.tick()
        #expect(restarted.events.isEmpty)
        #expect(!restarted.tap.engine.isActive)
    }

    @MainActor
    @Test
    func testNativeBypassInputDropsPendingSmoothTail() async {
        for bypass in 0..<3 {
            let fixture = MouseTapFixture()
            fixture.send(fixture.scroll())
            let native = fixture.scroll()
            switch bypass {
            case 0: native.flags = .maskCommand
            case 1: native.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            default: native.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
            }
            #expect(!fixture.send(native))
            fixture.tick()
            #expect(fixture.events.isEmpty)
            #expect(!fixture.tap.engine.isActive)
        }
    }

    @MainActor
    @Test
    func testTapDisableAndExplicitCancellationDropPendingOutput() async {
        for type in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            let fixture = MouseTapFixture()
            fixture.send(fixture.scroll())
            let event = fixture.scroll()
            #expect(fixture.tap.handle(type: type, event: event) != nil)
            fixture.tick()
            #expect(fixture.events.isEmpty)
            #expect(!fixture.tap.engine.isActive)
        }
        let fixture = MouseTapFixture()
        fixture.send(fixture.scroll())
        fixture.tap.cancelSmoothScroll()
        fixture.tick()
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testSmoothOutputIsMarkedAndRetainsInputLocation() async {
        let fixture = MouseTapFixture()
        let input = fixture.scroll()
        fixture.send(input)
        fixture.tick()
        #expect(!fixture.events.isEmpty)
        let output = fixture.events[0]
        #expect(output.getIntegerValueField(.eventSourceUserData) == MouseActionRunner.magic)
        #expect(output.getIntegerValueField(.scrollWheelEventIsContinuous) == 1)
        #expect(output.location == input.location)
        #expect(!fixture.send(output))
    }

    @MainActor
    @Test
    func testGestureNativeClickReplaysOriginalDownAndUpWithMagic() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        let down = fixture.mouse(.otherMouseDown)
        let up = fixture.mouse(.otherMouseUp)
        down.flags = .maskShift
        down.setIntegerValueField(.mouseEventClickState, value: 2)
        #expect(fixture.send(down))
        #expect(fixture.events.isEmpty)
        #expect(fixture.send(up))
        #expect(fixture.events.map(\.type) == [.otherMouseDown, .otherMouseUp])
        #expect(fixture.events[0].flags == .maskShift)
        #expect(fixture.events[0].getIntegerValueField(.mouseEventClickState) == 2)
        #expect(fixture.events[0].location == down.location)
        #expect(down.getIntegerValueField(.eventSourceUserData) == 0)
        for replay in fixture.events {
            #expect(replay.getIntegerValueField(.mouseEventButtonNumber) == 3)
            #expect(replay.getIntegerValueField(.eventSourceUserData) == MouseActionRunner.magic)
            #expect(!fixture.send(replay))
        }
        #expect(fixture.events.count == 2)
        #expect(fixture.actions.isEmpty)
    }

    @MainActor
    @Test
    func testGestureMappedClickUsesMappingCapturedAtDown() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        fixture.configuration.buttonActions = ["back": "spaceLeft"]
        fixture.send(fixture.mouse(.otherMouseDown))
        fixture.configuration.buttonActions = ["back": "spaceRight"]
        fixture.send(fixture.mouse(.otherMouseUp))
        #expect(fixture.actions == [.spaceLeft])
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testUnrelatedButtonDragsAndSessionsDoNotFireOrReplaceGesture() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        #expect(fixture.send(fixture.mouse(.otherMouseDown)))
        fixture.configuration.gestureButton = 4
        #expect(!fixture.send(fixture.mouse(.otherMouseDown, button: 4)))
        #expect(!fixture.send(fixture.mouse(.otherMouseDragged, button: 4, dy: -80)))
        #expect(!fixture.send(fixture.mouse(.otherMouseUp, button: 4)))
        #expect(fixture.actions.isEmpty)
        #expect(fixture.events.isEmpty)
        #expect(fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.events.map(\.type) == [.otherMouseDown, .otherMouseUp])
        #expect(fixture.events.allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == 3 })
    }

    @MainActor
    @Test
    func testMappedGestureWaitsForMatchingReleaseAndFiresOnce() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy", "down": "paste"]
        fixture.send(fixture.mouse(.otherMouseDown))
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: -34)))
        #expect(fixture.actions.isEmpty)
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: -1)))
        #expect(fixture.actions.isEmpty)
        // Recognition is locked; later movement and setting edits cannot replace it.
        fixture.configuration.gestureActions = ["up": "paste"]
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: 100)))
        #expect(fixture.actions.isEmpty)
        #expect(!fixture.send(fixture.mouse(.otherMouseUp, button: 4)))
        #expect(fixture.actions.isEmpty)
        #expect(fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.actions == [.copy])
        #expect(!fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.actions == [.copy])
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testStopCancelsRecognizedPendingGestureWithoutOutput() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        #expect(fixture.send(fixture.mouse(.otherMouseDown)))
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: -35)))
        #expect(fixture.actions.isEmpty)
        fixture.tap.stop()
        #expect(!fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.actions.isEmpty)
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testReentrantStopOnGestureReleaseDoesNotRestorePendingAction() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        fixture.didEmitAction = { [unowned fixture] in fixture.tap.stop() }
        #expect(fixture.send(fixture.mouse(.otherMouseDown)))
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dy: -35)))
        #expect(fixture.actions.isEmpty)
        #expect(fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.actions == [.copy])
        #expect(!fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(!fixture.send(fixture.mouse(.otherMouseDragged, dy: -40)))
        #expect(fixture.actions == [.copy])
        #expect(fixture.events.isEmpty)
    }

    @MainActor
    @Test
    func testUnmappedGestureDirectionRestoresOnlyItsNativeStream() async {
        let fixture = MouseTapFixture()
        fixture.configuration.gestureActions = ["up": "copy"]
        fixture.send(fixture.mouse(.otherMouseDown))
        #expect(fixture.send(fixture.mouse(.otherMouseDragged, dx: 40)))
        #expect(fixture.events.map(\.type) == [.otherMouseDown, .otherMouseDragged])
        #expect(fixture.events.allSatisfy {
            $0.getIntegerValueField(.eventSourceUserData) == MouseActionRunner.magic
        })
        #expect(!fixture.send(fixture.mouse(.otherMouseDragged, dx: 10)))
        #expect(!fixture.send(fixture.mouse(.otherMouseUp)))
        #expect(fixture.actions.isEmpty)
    }

    @MainActor
    @Test
    func testInvalidGestureMappingsAndUnknownButtonsDoNotEnableCapture() async {
        let invalid = MouseTapFixture()
        invalid.configuration.gestureActions = ["up": "unknown", "unrecognized": "copy"]
        #expect(!invalid.send(invalid.mouse(.otherMouseDown)))
        #expect(!invalid.send(invalid.mouse(.otherMouseUp)))

        let unknown = MouseTapFixture()
        unknown.configuration.gestureButton = 99
        unknown.configuration.gestureActions = ["up": "copy"]
        #expect(!unknown.send(unknown.mouse(.otherMouseDown, button: 99)))
        #expect(!unknown.send(unknown.mouse(.otherMouseDragged, button: 99, dy: -50)))
        #expect(!unknown.send(unknown.mouse(.otherMouseUp, button: 99)))
        #expect(unknown.actions.isEmpty)
        #expect(unknown.events.isEmpty)
    }

    @Test
    func testScrollAcceleratorBoostsRapidFlicksAndResetsOnPauseOrReverse() {
        var accel = ScrollAccelerator()
        #expect(accel.multiplier(dx: 0, dy: -12, at: 1.00) == 1.0)
        // Slow reading (> 0.18s) stays strictly at 1.0x
        #expect(accel.multiplier(dx: 0, dy: -12, at: 1.30) == 1.0)
        // Rapid consecutive flicks ramp smoothly above 1.0x up to <= 4.5x
        var last = 1.0
        for i in 1...10 {
            last = accel.multiplier(dx: 0, dy: -12, at: 1.30 + Double(i) * 0.04)
        }
        #expect(last > 2.0 && last <= 4.5)
        // Direction reversal resets immediately to 1.0x
        #expect(accel.multiplier(dx: 0, dy: 12, at: 1.74) == 1.0)
        // Pause resets to 1.0x
        #expect(accel.multiplier(dx: 0, dy: 12, at: 2.20) == 1.0)
    }

    @MainActor
    @Test
    func testSmoothScrollBypassesSystemLaunchpadOverlay() async {
        let fixture = MouseTapFixture()
        fixture.systemOverlayVisible = true
        let wheel = fixture.scroll()
        // Must pass through natively (not swallowed) so macOS System Launchpad pages cleanly.
        #expect(!fixture.send(wheel))
        #expect(!fixture.tap.engine.isActive)

        fixture.systemOverlayVisible = false
        fixture.time += 0.25
        #expect(fixture.send(fixture.scroll()))
        #expect(fixture.tap.engine.isActive)
    }
}
