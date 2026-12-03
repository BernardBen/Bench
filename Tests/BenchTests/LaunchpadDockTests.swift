import Testing
import AppKit
@testable import Bench

/// The Launchpad Dock toggle must be fully unit-testable without NSApp,
/// the real Dock, Launch Services, or subprocesses. All boundaries
/// (persistence, policy, tile state, reopen routing) are injected.
@MainActor
struct LaunchpadDockTests {
    // MARK: - reconcile matrix (enabled x dockVisible x systemLaunchpad)

    @Test(arguments: [
        // enabled, dockVisible, systemLaunchpad, expected policy (always 1 = accessory; standalone helper provides Dock tile)
        (true,  true,  true,  1),
        (true,  true,  false, 1),
        (true,  false, true,  1),
        (true,  false, false, 1),
        (false, true,  true,  1),
        (false, true,  false, 1),
        (false, false, true,  1),
        (false, false, false, 1),
    ])
    func reconcileMatrix(enabled: Bool, dockVisible: Bool, systemLaunchpad: Bool,
                         expected: Int) {
        let expectedPolicy: NSApplication.ActivationPolicy = expected == 0 ? .regular : .accessory
        var policy: NSApplication.ActivationPolicy = .accessory
        var sets: [NSApplication.ActivationPolicy] = []
        var tileStates: [Bool] = []
        DockIntegration.reconcile(launchpadEnabled: enabled, dockVisible: dockVisible,
                                  systemLaunchpadAvailable: systemLaunchpad,
                                  current: { policy },
                                  set: { policy = $0; sets.append($0) },
                                  applyTile: { tileStates.append($0) },
                                  tileIconAvailable: true)
        #expect(policy == expectedPolicy)
        #expect(tileStates == [false])
        if sets.isEmpty { #expect(policy == .accessory) }
    }

    @Test func reconcileIsIdempotentForRepeatedSameState() {
        var policy: NSApplication.ActivationPolicy = .regular
        var setCount = 0
        var tileCount = 0
        for _ in 0..<5 {
            DockIntegration.reconcile(launchpadEnabled: true, dockVisible: true,
                                      systemLaunchpadAvailable: true,
                                      current: { policy },
                                      set: { policy = $0; setCount += 1 },
                                      applyTile: { _ in tileCount += 1 },
                                      tileIconAvailable: true)
        }
        #expect(setCount == 1)
        #expect(tileCount == 5)
        #expect(policy == .accessory)
    }

    // MARK: - setDockLaunchpad boundary

    @Test func setDockLaunchpadKeepsBenchAccessoryAndClearsTile() {
        var policy: NSApplication.ActivationPolicy = .regular
        var sets: [NSApplication.ActivationPolicy] = []
        var tiles: [Bool] = []
        DockIntegration.setDockLaunchpad(visible: true, iconPath: "/fixture/BenchLaunchpad.icns",
                                         current: { policy },
                                         set: { policy = $0; sets.append($0) },
                                         applyTile: { tiles.append($0) })
        #expect(tiles == [false])
        #expect(sets == [.accessory])
        #expect(policy == .accessory)
    }

    @Test func setDockLaunchpadHiddenDemotesLegacyRegularPolicy() {
        var policy: NSApplication.ActivationPolicy = .regular
        var sets: [NSApplication.ActivationPolicy] = []
        var tiles: [Bool] = []
        DockIntegration.setDockLaunchpad(visible: false, iconPath: nil,
                                         current: { policy },
                                         set: { policy = $0; sets.append($0) },
                                         applyTile: { tiles.append($0) })
        #expect(tiles == [false])
        #expect(sets == [.accessory])
        #expect(policy == .accessory)
    }

    // MARK: - controller property persistence + policy application

    @Test func dockTogglePersistsAndAppliesCombinedPolicy() {
        var savedVisible: [Bool] = []
        var savedEnabled: [Bool] = []
        var policies: [(Bool, Bool)] = []
        let controller = LaunchpadController(
            enabled: true, launchpadDockVisible: false,
            presenter: StubDockPresenter(), catalog: { [] },
            iconLoader: { _ in NSImage(size: .zero) },
            saveEnabled: { savedEnabled.append($0) },
            saveDockVisible: { savedVisible.append($0) },
            applyPolicy: { policies.append(($0, $1)) },
            launchApplication: { _ in },
            schedule: { _, _ in {} }, clock: { 0 })
        #expect(controller.launchpadDockVisible == false)
        controller.launchpadDockVisible = true
        #expect(savedVisible == [true])
        #expect(policies.count == 1 && policies[0].0 == true && policies[0].1 == true)
        // Equal writes emit no side effects.
        controller.launchpadDockVisible = true
        #expect(savedVisible == [true])
        #expect(policies.count == 1 && policies[0].0 == true && policies[0].1 == true)
        controller.launchpadDockVisible = false
        #expect(savedVisible == [true, false])
        #expect(policies.count == 2 && policies[0] == (true, true) && policies[1] == (true, false))
        controller.enabled = false
        #expect(policies.last?.0 == false && policies.last?.1 == false)
        #expect(savedEnabled == [false])    }

    @Test func defaultSaveSinkIsNoOpInTests() {
        // The injected-default save sink must never touch UserDefaults.
        let controller = LaunchpadController(
            enabled: true, launchpadDockVisible: false,
            presenter: StubDockPresenter(), catalog: { [] },
            iconLoader: { _ in NSImage(size: .zero) },
            saveEnabled: { _ in },
            applyPolicy: { _, _ in },
            launchApplication: { _ in },
            schedule: { _, _ in {} }, clock: { 0 })
        controller.launchpadDockVisible = true
        #expect(controller.launchpadDockVisible)
    }

    // MARK: - reopen path selection (injected flag; no NSApp events)

    @Test func reopenRouteSelection() {
        // Pure routing decision mirrored from AppDelegate.applicationShouldHandleReopen:
        // 1. marked settings/self reopen requests consume the event,
        // 2. dock visible && enabled -> launchpad (even with system Launchpad),
        // 3. enabled && no system Launchpad -> launchpad (legacy),
        // 4. otherwise -> main window.
        func route(markedRequest: Bool, enabled: Bool, dockVisible: Bool, systemLaunchpad: Bool) -> String {
            if markedRequest { return "consume" }
            if DockIntegration.isDockLaunchpadVisible(launchpadEnabled: enabled, dockVisible: dockVisible) { return "launchpad" }
            if enabled, !systemLaunchpad { return "launchpad" }
            return "main"
        }
        #expect(route(markedRequest: false, enabled: true, dockVisible: true, systemLaunchpad: true) == "launchpad")
        #expect(route(markedRequest: false, enabled: true, dockVisible: true, systemLaunchpad: false) == "launchpad")
        #expect(route(markedRequest: false, enabled: true, dockVisible: false, systemLaunchpad: false) == "launchpad")
        #expect(route(markedRequest: false, enabled: true, dockVisible: false, systemLaunchpad: true) == "main")
        #expect(route(markedRequest: false, enabled: false, dockVisible: true, systemLaunchpad: true) == "main")
        #expect(route(markedRequest: false, enabled: false, dockVisible: false, systemLaunchpad: false) == "main")
        #expect(route(markedRequest: true, enabled: true, dockVisible: true, systemLaunchpad: true) == "consume")
    }

    // MARK: - fixture

    private final class StubDockPresenter: LaunchpadPresenting {
        func show(controller: LaunchpadController, session: UUID,
                  onReady: (Int) -> Void, onInput: @escaping (LaunchpadWindowInput) -> Bool,
                  onDeactivate: @escaping () -> Void) -> Bool { false }
        func hide(animated: Bool, completion: @escaping () -> Void) { completion() }
        func closeImmediately() {}
        func updatePageCount(_ count: Int) {}
    }
}
