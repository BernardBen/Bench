import Foundation
import Testing
@testable import Bench

/// Exercises the real center; no Carbon calls, UserDefaults, notifications, or UI.
@MainActor
private final class ShortcutFixture {
    struct Failure: LocalizedError {
        var errorDescription: String? { "fake registration conflict" }
    }

    var saved: [ShortcutAction: KeyCombo]
    var writes: [[ShortcutAction: KeyCombo]] = []
    var active: [UInt32: KeyCombo] = [:]
    var attempted: [(KeyCombo, UInt32)] = []
    var released: [UInt32] = []
    var blocked: [KeyCombo] = []
    var fired: [ShortcutAction] = []
    var loads = 0
    var installations = 0
    var failInstallation = false
    var enabled = true
    var isPreview = false
    var isUIInspection = false
    var receiver: (@MainActor (UInt32) -> Void)?

    init(saved: [ShortcutAction: KeyCombo] = [:]) { self.saved = saved }

    lazy var center = ShortcutCenter(dependencies: ShortcutCenterDependencies(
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
        load: { [unowned self] in self.loads += 1; return self.saved },
        persist: { [unowned self] in self.saved = $0; self.writes.append($0) },
        installHandler: { [unowned self] in
            self.installations += 1
            if self.failInstallation { throw Failure() }
            self.receiver = $0
        },
        trigger: { [unowned self] in self.fired.append($0) },
        registrationAllowed: { [unowned self] action in
            self.enabled && ShortcutRegistrationPolicy.allows(action, isPreview: self.isPreview,
                                                               isUIInspection: self.isUIInspection)
        }
    ))

    func start() {
        center.setClipboardModuleActive(true)
        center.setCaptureModuleActive(true)
        center.start()
    }

    func id(for combo: KeyCombo) throws -> UInt32 {
        try #require(active.first(where: { $0.value == combo })?.key)
    }

    static func custom(_ key: UInt32) -> KeyCombo {
        KeyCombo(keyCode: key, carbonModifiers: ShortcutAction.summon.defaultCombo.carbonModifiers)
    }

    static var customBindings: [ShortcutAction: KeyCombo] {
        Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.enumerated().map {
            ($0.element, custom(UInt32(100 + $0.offset)))
        })
    }
}

@MainActor
struct ShortcutCenterTests {
    @Test func loadsSavedValuesAndDefaultsWithoutStartingGlobalWork() {
        let saved = ShortcutFixture.custom(100)
        let fixture = ShortcutFixture(saved: [.summon: saved])
        #expect(fixture.center.combo(for: .summon) == saved)
        #expect(fixture.center.combo(for: .clipboard) == ShortcutAction.clipboard.defaultCombo)
        #expect(fixture.loads == 1)
        #expect(fixture.installations == 0)
        #expect(fixture.attempted.isEmpty)
        #expect(fixture.writes.isEmpty)
    }

    @Test func startIsIdempotentAndDoesNotPersist() {
        let fixture = ShortcutFixture()
        fixture.start()
        let original = fixture.active
        fixture.start()
        #expect(fixture.active == original)
        #expect(fixture.active.count == ShortcutAction.allCases.count)
        #expect(fixture.attempted.count == ShortcutAction.allCases.count)
        #expect(fixture.installations == 1)
        #expect(fixture.released.isEmpty)
        #expect(fixture.writes.isEmpty)
    }

    @Test func conflictRetainsOldRegistrationSavedComboAndDispatch() throws {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.start()
        let old = fixture.center.combo(for: .summon)
        let oldID = try fixture.id(for: old)
        let originalActive = fixture.active
        let originalSaved = fixture.saved
        let replacement = ShortcutFixture.custom(120)
        fixture.blocked = [replacement]
        fixture.center.set(replacement, for: .summon)
        #expect(fixture.active == originalActive)
        #expect(fixture.center.combo(for: .summon) == old)
        #expect(fixture.saved == originalSaved)
        #expect(fixture.writes.isEmpty)
        #expect(fixture.released.isEmpty)
        #expect(fixture.center.registrationErrors[.summon]?.contains("fake registration conflict") == true)
        fixture.receiver?(oldID)
        #expect(fixture.fired == [.summon])
    }

    @Test func successfulReplacementRetiresOldReverseIDAndPersistsOnce() throws {
        let fixture = ShortcutFixture()
        fixture.start()
        let oldID = try fixture.id(for: fixture.center.combo(for: .summon))
        let replacement = ShortcutFixture.custom(120)
        fixture.blocked = [replacement]
        fixture.center.set(replacement, for: .summon)
        let failedID = try #require(fixture.attempted.last?.1)
        fixture.blocked = []
        fixture.center.set(replacement, for: .summon)
        let newID = try fixture.id(for: replacement)
        #expect(fixture.released == [oldID])
        #expect(fixture.saved[.summon] == replacement)
        #expect(fixture.writes.count == 1)
        #expect(fixture.center.registrationErrors[.summon] == nil)
        fixture.receiver?(oldID)
        fixture.receiver?(failedID)
        fixture.receiver?(UInt32.max)
        #expect(fixture.fired.isEmpty)
        fixture.receiver?(newID)
        #expect(fixture.fired == [.summon])
        fixture.center.set(replacement, for: .summon)
        #expect(fixture.writes.count == 1)
        #expect(fixture.released == [oldID])
    }

    @Test func duplicateActionComboIsRejectedBeforeRegistrarOrPersistence() {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.start()
        let original = fixture.center.combos
        let active = fixture.active
        let attempts = fixture.attempted.count
        fixture.center.set(fixture.center.combo(for: .clipboard), for: .summon)
        #expect(fixture.center.combos == original)
        #expect(fixture.active == active)
        #expect(fixture.attempted.count == attempts)
        #expect(fixture.center.registrationErrors[.summon]?.contains("剪贴板历史") == true)
        #expect(fixture.writes.isEmpty)
    }

    @Test func resetFailureKeepsCustomBindingThenSuccessfulResetCommits() {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.start()
        let old = fixture.center.combo(for: .summon)
        fixture.blocked = [ShortcutAction.summon.defaultCombo]
        fixture.center.reset(.summon)
        #expect(fixture.center.combo(for: .summon) == old)
        #expect(fixture.saved[.summon] == old)
        #expect(fixture.active.values.contains(old))
        #expect(fixture.writes.isEmpty)
        fixture.blocked = []
        fixture.center.reset(.summon)
        #expect(fixture.center.combo(for: .summon) == ShortcutAction.summon.defaultCombo)
        #expect(fixture.saved[.summon] == ShortcutAction.summon.defaultCombo)
        #expect(!fixture.active.values.contains(old))
        #expect(fixture.writes.count == 1)
    }

    @Test func resetAllReassignsSwappedOwnedKeysWithoutReleasingThem() throws {
        let fixture = ShortcutFixture(saved: [
            .summon: ShortcutAction.clipboard.defaultCombo,
            .clipboard: ShortcutAction.summon.defaultCombo
        ])
        fixture.start()
        let summonKeyID = try fixture.id(for: ShortcutAction.summon.defaultCombo)
        let clipboardKeyID = try fixture.id(for: ShortcutAction.clipboard.defaultCombo)
        let originalActive = fixture.active
        fixture.center.resetAll()
        #expect(fixture.active == originalActive)
        #expect(fixture.attempted.count == ShortcutAction.allCases.count)
        #expect(fixture.released.isEmpty)
        #expect(fixture.writes.count == 1)
        for action in ShortcutAction.allCases {
            #expect(fixture.center.combo(for: action) == action.defaultCombo)
            #expect(fixture.saved[action] == action.defaultCombo)
        }
        fixture.receiver?(summonKeyID)
        fixture.receiver?(clipboardKeyID)
        #expect(fixture.fired == [.summon, .clipboard])
    }

    @Test func resetAllFailureRollsBackStagedKeysNotExistingKeys() throws {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.start()
        let originalActive = fixture.active
        let originalCombos = fixture.center.combos
        let originalSaved = fixture.saved
        fixture.blocked = [ShortcutAction.clipboard.defaultCombo]
        fixture.center.resetAll()
        #expect(fixture.center.combos == originalCombos)
        #expect(fixture.active == originalActive)
        #expect(fixture.saved == originalSaved)
        #expect(fixture.writes.isEmpty)
        #expect(fixture.released.count == 1)
        #expect(fixture.released.allSatisfy { originalActive[$0] == nil })
        #expect(fixture.center.registrationErrors[.clipboard] != nil)
        for id in fixture.released { fixture.receiver?(id) }
        #expect(fixture.fired.isEmpty)
        for action in ShortcutAction.allCases {
            fixture.receiver?(try fixture.id(for: try #require(originalCombos[action])))
        }
        #expect(fixture.fired == ShortcutAction.allCases)
        fixture.blocked = []
        fixture.center.resetAll()
        #expect(fixture.writes.count == 1)
        #expect(fixture.center.registrationErrors.isEmpty)
        #expect(fixture.active.count == ShortcutAction.allCases.count)
        for action in ShortcutAction.allCases { #expect(fixture.saved[action] == action.defaultCombo) }
        fixture.fired = []
        for id in originalActive.keys { fixture.receiver?(id) }
        #expect(fixture.fired.isEmpty)
    }

    @Test func resetAllFailureDoesNotPartiallyReassignSwappedKeys() throws {
        var saved = ShortcutFixture.customBindings
        saved[.summon] = ShortcutAction.clipboard.defaultCombo
        saved[.clipboard] = ShortcutFixture.custom(115)
        let fixture = ShortcutFixture(saved: saved)
        fixture.start()
        let original = fixture.active
        let oldSummonID = try fixture.id(for: ShortcutAction.clipboard.defaultCombo)
        fixture.blocked = [ShortcutAction.summon.defaultCombo]
        fixture.center.resetAll()
        #expect(fixture.active == original)
        #expect(fixture.center.combos == saved)
        #expect(fixture.saved == saved)
        #expect(fixture.writes.isEmpty)
        fixture.receiver?(oldSummonID)
        #expect(fixture.fired == [.summon])
    }

    @Test func startConflictRetriesOnlyMissingBindingWithoutSaving() {
        let fixture = ShortcutFixture()
        fixture.blocked = [ShortcutAction.summon.defaultCombo]
        fixture.start()
        #expect(fixture.active.count == ShortcutAction.allCases.count - 1)
        #expect(fixture.center.registrationErrors[.summon] != nil)
        let originalActive = fixture.active
        fixture.blocked = []
        fixture.start()
        #expect(fixture.active.count == ShortcutAction.allCases.count)
        #expect(fixture.attempted.count == ShortcutAction.allCases.count + 1)
        #expect(originalActive.allSatisfy { fixture.active[$0.key] == $0.value })
        #expect(fixture.center.registrationErrors.isEmpty)
        #expect(fixture.writes.isEmpty)
    }

    @Test func handlerFailureDoesNotRegisterOrSaveAndCanRetry() {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.failInstallation = true
        let original = fixture.center.combos
        fixture.center.reset(.summon)
        #expect(fixture.center.combos == original)
        #expect(fixture.attempted.isEmpty)
        #expect(fixture.writes.isEmpty)
        #expect(fixture.center.registrationErrors[.summon] != nil)
        fixture.failInstallation = false
        fixture.center.reset(.summon)
        #expect(fixture.installations == 2)
        #expect(fixture.active.count == 1)
        #expect(fixture.writes.count == 1)
    }

    @Test func inspectionNeverInstallsOrRegistersEvenThroughSetAndReset() {
        let fixture = ShortcutFixture(saved: ShortcutFixture.customBindings)
        fixture.isPreview = true
        fixture.isUIInspection = true
        fixture.start()
        fixture.center.set(ShortcutFixture.custom(120), for: .summon)
        fixture.center.reset(.summon)
        fixture.center.resetAll()
        fixture.start()
        #expect(fixture.installations == 0)
        #expect(fixture.receiver == nil)
        #expect(fixture.attempted.isEmpty)
        #expect(fixture.released.isEmpty)
        #expect(fixture.active.isEmpty)
        #expect(fixture.fired.isEmpty)
    }

    @Test func injectedCallbacksDispatchOnlyToTheirOwnCenter() throws {
        let first = ShortcutFixture()
        let second = ShortcutFixture()
        first.start()
        second.start()
        first.receiver?(try first.id(for: ShortcutAction.summon.defaultCombo))
        #expect(first.fired == [.summon])
        #expect(second.fired.isEmpty)
        second.receiver?(try second.id(for: ShortcutAction.clipboard.defaultCombo))
        #expect(first.fired == [.summon])
        #expect(second.fired == [.clipboard])
    }

    @Test func previewAllowsOnlyActiveClipboardAndPreservesConfigurableCombo() throws {
        let fixture = ShortcutFixture()
        fixture.isPreview = true
        fixture.center.start()
        #expect(fixture.active.isEmpty)
        #expect(fixture.installations == 0)
        let custom = ShortcutFixture.custom(120)
        fixture.center.set(custom, for: .clipboard)
        #expect(fixture.active.isEmpty)
        fixture.start()
        let id = try fixture.id(for: custom)
        #expect(fixture.active.count == 2) // clipboard + captureRegion
        fixture.receiver?(id)
        #expect(fixture.fired == [.clipboard])
        fixture.center.set(ShortcutFixture.custom(121), for: .summon)
        fixture.center.reset(.summon)
        #expect(fixture.active.count == 2)
        fixture.center.resetAll()
        #expect(fixture.active.values.contains(ShortcutAction.clipboard.defaultCombo))
        #expect(fixture.active.count == 2)
        #expect(fixture.attempted.allSatisfy {
            $0.0 == custom || $0.0 == ShortcutAction.clipboard.defaultCombo || $0.0 == ShortcutAction.captureRegion.defaultCombo
        })
    }

    @Test(arguments: [false, true])
    func clipboardStopUnregistersAndQueuedCallbacksStayInertAfterRestart(isPreview: Bool) throws {
        let fixture = ShortcutFixture()
        fixture.isPreview = isPreview
        let otherRegistrationCount = isPreview ? 1 : 2 // captureRegion (+ summon in production)
        fixture.start()
        let oldID = try fixture.id(for: ShortcutAction.clipboard.defaultCombo)
        fixture.receiver?(oldID)
        fixture.center.setClipboardModuleActive(false)
        fixture.center.setClipboardModuleActive(false)
        #expect(fixture.released == [oldID])
        #expect(fixture.active.count == otherRegistrationCount)
        fixture.receiver?(oldID)
        fixture.center.start()
        #expect(fixture.active.count == otherRegistrationCount)
        fixture.center.set(ShortcutFixture.custom(120), for: .clipboard)
        #expect(fixture.active.count == otherRegistrationCount)
        fixture.center.setClipboardModuleActive(true)
        let newID = try fixture.id(for: ShortcutFixture.custom(120))
        #expect(oldID != newID)
        fixture.receiver?(oldID)
        #expect(fixture.fired == [.clipboard])
        fixture.receiver?(newID)
        #expect(fixture.fired == [.clipboard, .clipboard])
    }

    @Test func inspectionPolicyBlocksEveryActionRegardlessOfBuildIdentity() {
        for preview in [true, false] {
            for action in ShortcutAction.allCases {
                #expect(!ShortcutRegistrationPolicy.allows(action, isPreview: preview, isUIInspection: true))
                #expect(ShortcutRegistrationPolicy.allows(action, isPreview: preview, isUIInspection: false)
                        == (!preview || action == .clipboard || action == .captureRegion))
            }
        }
    }

    @Test func clipboardShortcutHasNoGestureMonitorOrInputMonitoringIntegration() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let core = root.appendingPathComponent("Sources/Bench/Core")
        let source = try String(contentsOf: core.appendingPathComponent("ShortcutCenter.swift"), encoding: .utf8)
        for forbidden in ["CGEvent.tapCreate", "inputMonitoring", "addGlobalMonitorForEvents(matching: .keyDown", "addGlobalMonitorForEvents(matching: [.keyDown"] {
            #expect(!source.contains(forbidden))
        }
        #expect(!FileManager.default.fileExists(atPath: core.appendingPathComponent("DoubleCommandShortcut.swift").path))
        let views = try String(contentsOf: root.appendingPathComponent("Sources/Bench/Modules/Clipboard/ClipboardViews.swift"), encoding: .utf8)
        #expect(!views.contains(".inputMonitoring"))
    }

    @Test func doubleTapModifierDetectorTriggersOnCrispDoubleTapAndRejectsChordsOrHolds() throws {
        var detector = DoubleTapModifierDetector()

        // 1. Crisp double-tap Command (⌘⌘) triggers on second release
        #expect(detector.handleFlagsChanged(.command, at: 1.00) == nil)
        #expect(detector.handleFlagsChanged([], at: 1.08) == nil)
        #expect(detector.handleFlagsChanged(.command, at: 1.22) == nil)
        #expect(detector.handleFlagsChanged([], at: 1.30) == .command)

        // 2. Crisp double-tap Option (⌥⌥) triggers on second release
        #expect(detector.handleFlagsChanged(.option, at: 2.00) == nil)
        #expect(detector.handleFlagsChanged([], at: 2.06) == nil)
        #expect(detector.handleFlagsChanged(.option, at: 2.20) == nil)
        #expect(detector.handleFlagsChanged([], at: 2.27) == .option)

        // 3. Long hold (> maxTapDuration) does not trigger
        #expect(detector.handleFlagsChanged(.command, at: 3.00) == nil)
        #expect(detector.handleFlagsChanged([], at: 3.45) == nil)
        #expect(detector.handleFlagsChanged(.command, at: 3.55) == nil)
        #expect(detector.handleFlagsChanged([], at: 3.62) == nil)

        // 4. Multi-modifier chord (⌘ + ⇧) poisons the tap
        #expect(detector.handleFlagsChanged(.command, at: 4.00) == nil)
        #expect(detector.handleFlagsChanged([.command, .shift], at: 4.05) == nil)
        #expect(detector.handleFlagsChanged([], at: 4.10) == nil)
        #expect(detector.handleFlagsChanged(.command, at: 4.20) == nil)
        #expect(detector.handleFlagsChanged([], at: 4.26) == nil)

        // 4b. Repeated ⌘C chords (cancelInFlightTap during ⌘ hold) never trigger ⌘⌘
        #expect(detector.handleFlagsChanged(.command, at: 5.00) == nil)
        detector.cancelInFlightTap() // 'C' keyDown or pasteboard change
        #expect(detector.handleFlagsChanged([], at: 5.08) == nil)
        #expect(detector.handleFlagsChanged(.command, at: 5.18) == nil)
        detector.cancelInFlightTap() // second 'C' keyDown or pasteboard change
        #expect(detector.handleFlagsChanged([], at: 5.26) == nil)

        // 4c. Intervening click/key between taps cancels the pair without poisoning the next real ⌘⌘
        #expect(detector.handleFlagsChanged(.command, at: 6.00) == nil)
        #expect(detector.handleFlagsChanged([], at: 6.06) == nil)
        detector.cancelInFlightTap() // mouse click while no modifier is held
        #expect(detector.handleFlagsChanged(.command, at: 6.14) == nil)
        #expect(detector.handleFlagsChanged([], at: 6.20) == nil) // first tap of fresh pair
        #expect(detector.handleFlagsChanged(.command, at: 6.32) == nil)
        #expect(detector.handleFlagsChanged([], at: 6.38) == .command) // triggers cleanly

        // 5. KeyCombo double-tap display & Codable round-trip
        let cmdDouble = try #require(KeyCombo.doubleTap(modifierFlag: .command))
        let optDouble = try #require(KeyCombo.doubleTap(modifierFlag: .option))
        #expect(cmdDouble.isDoubleTapModifier)
        #expect(cmdDouble.display == "⌘⌘")
        #expect(optDouble.display == "⌥⌥")
        let encoded = try JSONEncoder().encode(cmdDouble)
        let decoded = try JSONDecoder().decode(KeyCombo.self, from: encoded)
        #expect(decoded == cmdDouble)
        #expect(decoded.doubleTapModifierFlag == .command)
    }

    @Test func externalCombosProviderBlocksConflictingShortcutWithoutMutatingState() {
        let fixture = ShortcutFixture()
        let pickerCombo = WindowTilingShortcutKind.splitPicker.defaultCombo
        fixture.center.externalCombosProvider = {
            [(WindowTilingShortcutKind.splitPicker.title, pickerCombo)]
        }
        fixture.start()
        let beforeActive = fixture.active

        fixture.center.set(pickerCombo, for: .summon)
        #expect(fixture.center.combo(for: .summon) == ShortcutAction.summon.defaultCombo)
        #expect(fixture.center.registrationErrors[.summon]?.contains(WindowTilingShortcutKind.splitPicker.title) == true)
        #expect(fixture.writes.isEmpty)
        #expect(fixture.active == beforeActive)
    }

}
