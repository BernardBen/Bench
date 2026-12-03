import Foundation
import CoreGraphics
import Carbon.HIToolbox
import Testing
@testable import Bench

@MainActor
private final class HotKeysFixture {
    struct Failure: LocalizedError {
        var errorDescription: String? { "fake window hotkey conflict" }
    }

    var saved: [WindowTilingShortcutKind: KeyCombo]
    var writes: [[WindowTilingShortcutKind: KeyCombo]] = []
    var active: [UInt32: KeyCombo] = [:]
    var attempted: [(KeyCombo, UInt32)] = []
    var released: [UInt32] = []
    var blocked: [KeyCombo] = []
    var external: [(title: String, combo: KeyCombo)] = []
    var triggered: [WindowTilingShortcutKind] = []
    var handlerCallbacks: [WindowTilingShortcutKind] = []
    var registrationAllowed = true
    var installations = 0
    var failInstallation = false
    var receiver: (@MainActor (UInt32) -> Void)?

    init(saved: [WindowTilingShortcutKind: KeyCombo] = [:]) {
        self.saved = saved
    }

    lazy var hotKeys: WindowTilingHotKeys = {
        let manager = WindowTilingHotKeys(dependencies: WindowTilingHotKeyDependencies(
            register: { [unowned self] combo, id in
                self.attempted.append((combo, id))
                guard !self.blocked.contains(combo), !self.active.values.contains(combo) else {
                    throw Failure()
                }
                self.active[id] = combo
            },
            unregister: { [unowned self] id in
                self.released.append(id)
                self.active[id] = nil
            },
            load: { [unowned self] in self.saved },
            persist: { [unowned self] in
                self.saved = $0
                self.writes.append($0)
            },
            installHandler: { [unowned self] callback in
                self.installations += 1
                if self.failInstallation { throw Failure() }
                self.receiver = callback
            },
            trigger: { [unowned self] kind in
                self.triggered.append(kind)
            },
            externalCombos: { [unowned self] in self.external },
            registrationAllowed: { [unowned self] in self.registrationAllowed }
        ))
        manager.onTrigger = { [unowned self] kind in
            self.handlerCallbacks.append(kind)
        }
        return manager
    }()

    func id(for combo: KeyCombo) throws -> UInt32 {
        try #require(active.first(where: { $0.value == combo })?.key)
    }

    static func custom(_ keyCode: UInt32) -> KeyCombo {
        KeyCombo(keyCode: keyCode, carbonModifiers: WindowTilingShortcutKind.splitPicker.defaultCombo.carbonModifiers)
    }
}

struct WindowTilingTests {
    // Primary display: 1920x1080, 25pt menu bar at top, 65pt Dock at bottom
    // AppKit visibleFrame: x=0, y=65, w=1920, h=990 (AX y = 1080 - (65+990) = 25)
    private let primaryHeight: CGFloat = 1080
    private let primaryScreen = WindowTilingScreen(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 65, width: 1920, height: 990)
    )

    @Test func multiMonitorCoordinatesConvertAccuratelyAboveBelowAndRight() {
        let rightMonitor = WindowTilingScreen(
            frame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1415)
        )
        let topMonitor = WindowTilingScreen(
            frame: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 1080, width: 1920, height: 1055)
        )
        let bottomMonitor = WindowTilingScreen(
            frame: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: -1080, width: 1920, height: 1055)
        )
        let screens = [primaryScreen, rightMonitor, topMonitor, bottomMonitor]

        // Right monitor: AppKit maxY = 1415 -> AX y = 1080 - 1415 = -335
        let onRight = CGRect(x: 2100, y: -100, width: 800, height: 600)
        #expect(WindowTilingLayout.screen(containingAXRect: onRight, screens: screens, primaryScreenHeight: primaryHeight) == rightMonitor)
        let maxRight = WindowSplitLayout.fullWorkAreaAXRect(in: rightMonitor, primaryScreenHeight: primaryHeight, gap: 0)
        #expect(maxRight == CGRect(x: 1920, y: -335, width: 2560, height: 1415))

        // Top monitor: AppKit maxY = 2135 -> AX y = 1080 - 2135 = -1055
        let onTop = CGRect(x: 100, y: -500, width: 600, height: 400)
        #expect(WindowTilingLayout.screen(containingAXRect: onTop, screens: screens, primaryScreenHeight: primaryHeight) == topMonitor)
        let leftTop = WindowSplitLayout.slotAXRects(
            for: .leftRight, in: topMonitor, primaryScreenHeight: primaryHeight, gap: 0
        )
        #expect(leftTop[0] == CGRect(x: 0, y: -1055, width: 960, height: 1055))

        // Bottom monitor: AppKit maxY = -25 -> AX y = 1080 - (-25) = 1105
        let onBottom = CGRect(x: 100, y: 1200, width: 600, height: 400)
        #expect(WindowTilingLayout.screen(containingAXRect: onBottom, screens: screens, primaryScreenHeight: primaryHeight) == bottomMonitor)
        let maxBottom = WindowSplitLayout.fullWorkAreaAXRect(in: bottomMonitor, primaryScreenHeight: primaryHeight, gap: 0)
        #expect(maxBottom == CGRect(x: 0, y: 1105, width: 1920, height: 1055))
    }

    @Test func leftNegativeXSecondaryDisplayCalculatesExactAXCoordinates() {
        let primary900 = WindowTilingScreen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let leftExternal = WindowTilingScreen(
            frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: 64, width: 1920, height: 1016)
        )
        let height: CGFloat = 900
        let screens = [primary900, leftExternal]

        let onLeft = CGRect(x: -1800, y: 100, width: 1000, height: 700)
        #expect(WindowTilingLayout.screen(containingAXRect: onLeft, screens: screens, primaryScreenHeight: height) == leftExternal)

        let slots = WindowSplitLayout.slotAXRects(
            for: .leftRight, in: leftExternal, primaryScreenHeight: height, gap: 0
        )
        #expect(slots[0] == CGRect(x: -1920, y: -180, width: 960, height: 1016))
        #expect(slots[1] == CGRect(x: -960, y: -180, width: 960, height: 1016))
    }

    @Test @MainActor func hotKeysRespectActivationConflictDetectionAndRollback() throws {
        let fixture = HotKeysFixture()
        let manager = fixture.hotKeys
        #expect(manager.totalActionCount == 2)
        #expect(manager.pickerCombo == WindowTilingShortcutKind.splitPicker.defaultCombo)
        #expect(manager.restoreCombo == WindowTilingShortcutKind.restoreSplit.defaultCombo)

        // Starts inert before setActive(true)
        #expect(!manager.isActive)
        #expect(fixture.active.isEmpty)
        #expect(manager.registeredCount == 0)

        // Activate registers both global shortcuts cleanly with 1 Carbon event handler
        manager.setActive(true)
        #expect(manager.isActive)
        #expect(manager.registeredCount == 2)
        #expect(fixture.installations == 1)
        #expect(fixture.active.count == 2)

        // Dispatch triggers both splitPicker and restoreSplit
        let pickerID = try fixture.id(for: manager.pickerCombo)
        let restoreID = try fixture.id(for: manager.restoreCombo)
        fixture.receiver?(pickerID)
        fixture.receiver?(restoreID)
        #expect(fixture.triggered == [.splitPicker, .restoreSplit])
        #expect(fixture.handlerCallbacks == [.splitPicker, .restoreSplit])

        // Reject internal conflict between picker and restore
        manager.set(manager.pickerCombo, for: .restoreSplit)
        #expect(manager.combo(for: .restoreSplit) == WindowTilingShortcutKind.restoreSplit.defaultCombo)
        #expect(manager.registrationErrors[.restoreSplit] != nil)
        manager.set(WindowTilingShortcutKind.restoreSplit.defaultCombo, for: .splitPicker)
        #expect(manager.combo(for: .splitPicker) == WindowTilingShortcutKind.splitPicker.defaultCombo)
        #expect(manager.registrationErrors[.splitPicker] != nil)

        // Reject external conflict (e.g. Showcase/Clipboard ShortcutAction)
        let summonCombo = ShortcutAction.summon.defaultCombo
        fixture.external = [(ShortcutAction.summon.title, summonCombo)]
        manager.set(summonCombo, for: .splitPicker)
        #expect(manager.combo(for: .splitPicker) == WindowTilingShortcutKind.splitPicker.defaultCombo)
        #expect(manager.registrationErrors[.splitPicker] != nil)

        // Staged registration rollback preserves old combo on Carbon register error
        let blockedCombo = HotKeysFixture.custom(UInt32(kVK_ANSI_B))
        fixture.blocked = [blockedCombo]
        manager.set(blockedCombo, for: .splitPicker)
        #expect(manager.combo(for: .splitPicker) == WindowTilingShortcutKind.splitPicker.defaultCombo)
        #expect(manager.registrationErrors[.splitPicker] != nil)
        #expect(fixture.active.count == 2)

        // Valid change persists & swaps handler cleanly
        fixture.blocked = []
        let customPicker = HotKeysFixture.custom(UInt32(kVK_ANSI_P))
        manager.set(customPicker, for: .splitPicker)
        #expect(manager.combo(for: .splitPicker) == customPicker)
        #expect(fixture.writes.count == 1)
        #expect(manager.registrationErrors[.splitPicker] == nil)

        // ResetAll restores default combos without losing registrations
        manager.resetAll()
        #expect(manager.combo(for: .splitPicker) == WindowTilingShortcutKind.splitPicker.defaultCombo)
        #expect(manager.combo(for: .restoreSplit) == WindowTilingShortcutKind.restoreSplit.defaultCombo)
        #expect(fixture.active.count == 2)

        // Deactivate unregisters all and ignores queued stale callbacks
        manager.setActive(false)
        #expect(fixture.active.isEmpty)
        #expect(manager.registeredCount == 0)
        fixture.receiver?(pickerID)
        fixture.receiver?(restoreID)
        #expect(fixture.triggered == [.splitPicker, .restoreSplit])
    }

    @Test func subroleFilterAllowsCustomAppWindowsAndExcludesPanelsAndSheets() {
        #expect(WindowTilingLayout.supportsSubrole("AXStandardWindow"))
        #expect(WindowTilingLayout.supportsSubrole("AXDialog"))
        #expect(WindowTilingLayout.supportsSubrole("AXUnknown"))
        #expect(WindowTilingLayout.supportsSubrole(nil))
        #expect(WindowTilingLayout.supportsSubrole(""))

        #expect(!WindowTilingLayout.supportsSubrole("AXSheet"))
        #expect(!WindowTilingLayout.supportsSubrole("AXSystemDialog"))
        #expect(!WindowTilingLayout.supportsSubrole("AXFloatingWindow"))
        #expect(!WindowTilingLayout.supportsSubrole("AXSystemFloatingWindow"))
        #expect(!WindowTilingLayout.supportsSubrole("AXPopover"))
    }

    @Test func splitPresetRouteParserHandlesAllVariantsAndAliases() {
        for preset in WindowSplitPreset.allCases {
            #expect(WindowSplitPreset.fromRoute(preset.rawValue) == preset)
        }
        #expect(WindowSplitPreset.fromRoute("lr") == .leftRight)
        #expect(WindowSplitPreset.fromRoute("LEFT-RIGHT") == .leftRight)
        #expect(WindowSplitPreset.fromRoute("lr-main") == .leftMainRightSide)
        #expect(WindowSplitPreset.fromRoute("main-side") == .leftMainRightSide)
        #expect(WindowSplitPreset.fromRoute("65-35") == .leftMainRightSide)
        #expect(WindowSplitPreset.fromRoute("3col") == .threeColumns)
        #expect(WindowSplitPreset.fromRoute("stack") == .mainAndStack)
        #expect(WindowSplitPreset.fromRoute("") == nil)
        #expect(WindowSplitPreset.fromRoute("topBottom") == nil)
        #expect(WindowSplitPreset.fromRoute("grid4") == nil)
    }

    @Test func splitLayoutsProduceExactNonOverlappingSlotsAcrossGapsAndDisplays() {
        let screens: [(WindowTilingScreen, CGFloat)] = [
            (WindowTilingScreen(
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 0, y: 64, width: 1920, height: 991)
            ), 1080),
            (WindowTilingScreen(
                frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: -1920, y: 64, width: 1920, height: 1016)
            ), 900)
        ]

        for (screen, primaryH) in screens {
            for gap in WindowTilingGap.allCases {
                let g = gap.cgFloat
                let area = WindowSplitLayout.fullWorkAreaAXRect(in: screen, primaryScreenHeight: primaryH, gap: g)

                for preset in WindowSplitPreset.allCases {
                    let rects = WindowSplitLayout.slotAXRects(
                        for: preset,
                        in: screen,
                        primaryScreenHeight: primaryH,
                        gap: g
                    )
                    #expect(rects.count == preset.slotCount)

                    for rect in rects {
                        #expect(rect.minX >= area.minX)
                        #expect(rect.minY >= area.minY)
                        #expect(rect.maxX <= area.maxX)
                        #expect(rect.maxY <= area.maxY)
                        #expect(rect.width > 0 && rect.height > 0)
                    }

                    for i in 0..<rects.count {
                        for j in (i + 1)..<rects.count {
                            let overlap = rects[i].intersection(rects[j])
                            #expect(overlap.isNull || overlap.isEmpty)
                        }
                    }

                    switch preset {
                    case .leftRight:
                        #expect(rects[1].minX - rects[0].maxX == g)
                        #expect(abs(rects[0].width - rects[1].width) <= 1)

                    case .leftMainRightSide:
                        #expect(rects[1].minX - rects[0].maxX == g)
                        #expect(rects[0].width == Foundation.round((area.width - g) * 0.65))
                        #expect(rects[0].width + g + rects[1].width == area.width)

                    case .threeColumns:
                        #expect(rects[1].minX - rects[0].maxX == g)
                        #expect(rects[2].minX - rects[1].maxX == g)

                    case .mainAndStack:
                        #expect(rects[1].minX - rects[0].maxX == g)
                        #expect(rects[2].minX - rects[0].maxX == g)
                        #expect(rects[2].minY - rects[1].maxY == g)
                        #expect(rects[0].height == area.height)
                    }
                }
            }
        }
    }

    @Test func splitPickerSessionTracksToggleDeselectAndPresetSwitching() {
        var twoPane = WindowSplitPickerSession<String>(preset: .leftRight)
        #expect(twoPane.activeSlotIndex == 0)
        #expect(!twoPane.isComplete)

        let complete1 = twoPane.toggleAssign("safari")
        #expect(!complete1)
        #expect(twoPane.slotIndex(for: "safari") == 0)
        #expect(twoPane.activeSlotIndex == 1)

        // Toggle already-assigned item clears it and re-focuses that slot.
        let afterDeselect = twoPane.toggleAssign("safari")
        #expect(!afterDeselect)
        #expect(twoPane.slotIndex(for: "safari") == nil)
        #expect(twoPane.activeSlotIndex == 0)

        let reselect = twoPane.toggleAssign("safari")
        #expect(!reselect)
        let complete2 = twoPane.toggleAssign("xcode")
        #expect(complete2)
        #expect(twoPane.slots == ["safari", "xcode"])

        // Upgrading 2-slot selection to 3-slot layout keeps slots 0 & 1 and focuses slot 2.
        twoPane.switchPreset(.mainAndStack)
        #expect(twoPane.preset == .mainAndStack)
        #expect(twoPane.slots == ["safari", "xcode", nil])
        #expect(twoPane.activeSlotIndex == 2)
        let complete3 = twoPane.toggleAssign("terminal")
        #expect(complete3)
        #expect(twoPane.slots == ["safari", "xcode", "terminal"])

        // Switching from 3-slot back to 2-slot retains first two selections cleanly.
        twoPane.switchPreset(.leftMainRightSide)
        #expect(twoPane.preset == .leftMainRightSide)
        #expect(twoPane.slots == ["safari", "xcode"])
    }

    @Test func twoAndThreeWindowGroupRestoreRestoresAllMembersInOrder() {
        var state = WindowSplitGroupState<String>()
        let m1 = WindowSplitGroupMember(id: "win1", appName: "Safari", windowTitle: "Docs", originalAXRect: CGRect(x: 40, y: 80, width: 900, height: 700))
        let m2 = WindowSplitGroupMember(id: "win2", appName: "Xcode", windowTitle: "Bench", originalAXRect: CGRect(x: 200, y: 120, width: 1000, height: 800))
        let m3 = WindowSplitGroupMember(id: "win3", appName: "Notes", windowTitle: "Todo", originalAXRect: CGRect(x: 420, y: 200, width: 520, height: 600))

        state.recordApplied(preset: .leftMainRightSide, members: [m1, m2])
        #expect(state.isActive)
        #expect(state.preset == .leftMainRightSide)
        #expect(state.restorableCount == 2)

        let restored2 = state.popRestoreAll()
        #expect(restored2 == [m1, m2])
        #expect(!state.isActive)
        #expect(state.restorableCount == 0)
        #expect(state.popRestoreAll().isEmpty)

        state.recordApplied(preset: .threeColumns, members: [m1, m2, m3])
        #expect(state.isActive)
        #expect(state.restorableCount == 3)

        let restored3 = state.popRestoreAll()
        #expect(restored3 == [m1, m2, m3])
        #expect(!state.isActive)
        #expect(state.restorableCount == 0)
    }

    @Test(arguments: [WindowSplitPreset.threeColumns, .mainAndStack])
    func threeWaySplitAutoDowngradesToLeftRightPreservingOriginals(preset: WindowSplitPreset) {
        let origA = CGRect(x: 50, y: 60, width: 700, height: 600)
        let origB = CGRect(x: 150, y: 90, width: 820, height: 700)
        let origC = CGRect(x: 320, y: 140, width: 640, height: 550)
        let mA = WindowSplitGroupMember(id: "A", appName: "AppA", windowTitle: "A", originalAXRect: origA)
        let mB = WindowSplitGroupMember(id: "B", appName: "AppB", windowTitle: "B", originalAXRect: origB)
        let mC = WindowSplitGroupMember(id: "C", appName: "AppC", windowTitle: "C", originalAXRect: origC)

        // Explicit removal via picker/menu restores the removed window and preserves A & C's original rects
        var explicitState = WindowSplitGroupState<String>()
        explicitState.recordApplied(preset: preset, members: [mA, mB, mC])
        let explicitPlan = explicitState.handleMembersRemoved(["B"], explicitRemoval: true)
        #expect(explicitPlan == .downgradeToLeftRight(remaining: [mA, mC], restoredRemoved: [mB]))
        #expect(explicitState.isActive)
        #expect(explicitState.preset == .leftRight)
        #expect(explicitState.activeMembers == [mA, mC])
        #expect(explicitState.restorableCount == 2)
        #expect(explicitState.popRestoreAll() == [mA, mC])

        // Closing window in background does NOT restore closed window, still downgrades remaining 2 to 1:1
        var bgState = WindowSplitGroupState<String>()
        bgState.recordApplied(preset: preset, members: [mA, mB, mC])
        let bgPlan = bgState.handleMembersRemoved(["A"], explicitRemoval: false)
        #expect(bgPlan == .downgradeToLeftRight(remaining: [mB, mC], restoredRemoved: []))
        #expect(bgState.preset == .leftRight)
        #expect(bgState.activeMembers == [mB, mC])
        #expect(bgState.popRestoreAll() == [mB, mC])
    }

    @Test func twoWaySplitCloseAutomaticallyExitsAndRestoresRemaining() {
        let mA = WindowSplitGroupMember(id: "A", appName: "AppA", windowTitle: "A", originalAXRect: CGRect(x: 20, y: 40, width: 700, height: 600))
        let mB = WindowSplitGroupMember(id: "B", appName: "AppB", windowTitle: "B", originalAXRect: CGRect(x: 120, y: 80, width: 800, height: 700))

        // Background close of B exits split and restores surviving A
        var bgState = WindowSplitGroupState<String>()
        bgState.recordApplied(preset: .leftRight, members: [mA, mB])
        let bgPlan = bgState.handleMembersRemoved(["B"], explicitRemoval: false)
        #expect(bgPlan == .exitRestoreRemaining(remaining: mA, restoredRemoved: []))
        #expect(!bgState.isActive)
        #expect(bgState.restorableCount == 0)

        // Explicit removal of A via UI exits split and restores both A (removed) and B (remaining)
        var explicitState = WindowSplitGroupState<String>()
        explicitState.recordApplied(preset: .leftMainRightSide, members: [mA, mB])
        let explicitPlan = explicitState.handleMembersRemoved(["A"], explicitRemoval: true)
        #expect(explicitPlan == .exitRestoreRemaining(remaining: mB, restoredRemoved: [mA]))
        #expect(!explicitState.isActive)
        #expect(explicitState.restorableCount == 0)
    }

    @Test func batchRemovalReSplitOriginalPreservationAndIdempotency() {
        let origA = CGRect(x: 10, y: 30, width: 650, height: 520)
        let origB = CGRect(x: 100, y: 50, width: 720, height: 600)
        let origC = CGRect(x: 300, y: 80, width: 680, height: 580)
        let mA = WindowSplitGroupMember(id: "A", appName: "AppA", windowTitle: "A", originalAXRect: origA)
        let mB = WindowSplitGroupMember(id: "B", appName: "AppB", windowTitle: "B", originalAXRect: origB)
        let mC = WindowSplitGroupMember(id: "C", appName: "AppC", windowTitle: "C", originalAXRect: origC)

        var state = WindowSplitGroupState<String>()
        state.recordApplied(preset: .leftRight, members: [mA, mB])

        // Re-splitting A while A is still in restore archive keeps A's very first pre-split rect
        let resplitA = WindowSplitGroupMember(id: "A", appName: "AppA", windowTitle: "A", originalAXRect: CGRect(x: 0, y: 25, width: 960, height: 990))
        state.recordApplied(preset: .threeColumns, members: [resplitA, mB, mC])
        #expect(state.activeMembers[0].originalAXRect == origA)

        // Unknown & duplicate removal is ignored safely
        let unknownPlan = state.handleMembersRemoved(["Z"], explicitRemoval: true)
        #expect(unknownPlan == .ignore)

        // Batch removal of 2 windows at once exits and restores the single survivor
        let batchPlan = state.handleMembersRemoved(["A", "C"], explicitRemoval: false)
        #expect(batchPlan == .exitRestoreRemaining(remaining: mB, restoredRemoved: []))
        #expect(!state.isActive)
        #expect(state.restorableCount == 0)

        let repeatPlan = state.handleMembersRemoved(["B"], explicitRemoval: false)
        #expect(repeatPlan == .ignore)
    }
}
