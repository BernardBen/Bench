import Testing
import AppKit
@testable import Bench

struct DockIntegrationTests {
    @Test func benchItselfAlwaysRemainsAccessoryInDock() {
        #expect(DockIntegration.activationPolicy(launchpadEnabled: true, systemLaunchpadAvailable: true) == .accessory)
        #expect(DockIntegration.activationPolicy(launchpadEnabled: false, systemLaunchpadAvailable: true) == .accessory)
        #expect(DockIntegration.activationPolicy(launchpadEnabled: true, systemLaunchpadAvailable: false) == .accessory)
        #expect(DockIntegration.activationPolicy(launchpadEnabled: false, systemLaunchpadAvailable: false) == .accessory)
        #expect(DockIntegration.activationPolicy(launchpadEnabled: true, dockVisible: true, systemLaunchpadAvailable: true) == .accessory)
        #expect(DockIntegration.activationPolicy(launchpadEnabled: true, dockVisible: true, systemLaunchpadAvailable: false) == .accessory)
    }

    @Test func visibilityRequiresBothToggleAndModule() {
        #expect(DockIntegration.isDockLaunchpadVisible(launchpadEnabled: true, dockVisible: true))
        #expect(!DockIntegration.isDockLaunchpadVisible(launchpadEnabled: false, dockVisible: true))
        #expect(!DockIntegration.isDockLaunchpadVisible(launchpadEnabled: true, dockVisible: false))
        #expect(!DockIntegration.isDockLaunchpadVisible(launchpadEnabled: false, dockVisible: false))
    }

    @MainActor
    @Test func reconcileKeepsBenchAccessoryAndClearsLegacyTile() {
        var policy: NSApplication.ActivationPolicy = .regular
        var changes: [NSApplication.ActivationPolicy] = []
        var tiles: [Bool] = []
        for _ in 0..<5 {
            DockIntegration.reconcile(launchpadEnabled: true, dockVisible: true,
                                      systemLaunchpadAvailable: false,
                                      current: { policy }, set: { policy = $0; changes.append($0) },
                                      applyTile: { tiles.append($0) })
        }
        #expect(policy == .accessory)
        #expect(changes == [.accessory])
        #expect(tiles == [false, false, false, false, false])
    }

    // MARK: - DockPlistTransform

    @Test func addingBenchTileInsertsImmediatelyNextToSystemLaunchpadAndIsIdempotent() {
        let sysTile = DockPlistTransform.makeTile(
            appURL: DockPlistTransform.systemLaunchpadURL,
            label: "启动台",
            bundleID: DockPlistTransform.systemLaunchpadBundleID
        )
        let safariTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Applications/Safari.app"),
            label: "Safari",
            bundleID: "com.apple.Safari"
        )
        let benchBundle = "com.ben.bench.preview.launchpad-tile"
        let benchTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Users/test/Applications/启动台.app"),
            label: "启动台",
            bundleID: benchBundle
        )

        let initial = [safariTile, sysTile]
        let added = DockPlistTransform.addingBenchTile(initial, tile: benchTile, bundleID: benchBundle, fallbackIndex: 0)
        #expect(added.changed)
        #expect(added.apps.count == 3)
        #expect(DockPlistTransform.isSystemLaunchpadTile(added.apps[1]))
        #expect(DockPlistTransform.isBenchTile(added.apps[2], bundleID: benchBundle))

        let repeated = DockPlistTransform.addingBenchTile(added.apps, tile: benchTile, bundleID: benchBundle, fallbackIndex: 0)
        #expect(!repeated.changed)
        #expect(repeated.apps.count == 3)
    }

    @Test func removingBenchTileLeavesSystemLaunchpadAndOtherAppsIntact() {
        let sysTile = DockPlistTransform.makeTile(
            appURL: DockPlistTransform.systemLaunchpadURL,
            label: "启动台",
            bundleID: DockPlistTransform.systemLaunchpadBundleID
        )
        let safariTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Applications/Safari.app"),
            label: "Safari",
            bundleID: "com.apple.Safari"
        )
        let benchBundle = "com.ben.bench.launchpad-tile"
        let benchTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Users/test/Applications/启动台.app"),
            label: "启动台",
            bundleID: benchBundle
        )

        let removed = DockPlistTransform.removingBenchTile([sysTile, benchTile, safariTile], bundleID: benchBundle)
        #expect(removed.changed)
        #expect(removed.apps.count == 2)
        #expect(DockPlistTransform.isSystemLaunchpadTile(removed.apps[0]))
        #expect(!removed.apps.contains(where: { DockPlistTransform.isBenchTile($0, bundleID: benchBundle) }))
    }

    @Test func hidingAndRestoringSystemLaunchpadPreservesExactSlot() {
        let safariTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Applications/Safari.app"),
            label: "Safari",
            bundleID: "com.apple.Safari"
        )
        let sysTile = DockPlistTransform.makeTile(
            appURL: DockPlistTransform.systemLaunchpadURL,
            label: "启动台",
            bundleID: DockPlistTransform.systemLaunchpadBundleID
        )
        let benchBundle = "com.ben.bench.preview.launchpad-tile"
        let benchTile = DockPlistTransform.makeTile(
            appURL: URL(fileURLWithPath: "/Users/test/Applications/启动台.app"),
            label: "启动台",
            bundleID: benchBundle
        )

        let initial = [safariTile, sysTile, benchTile]
        let hidden = DockPlistTransform.hidingSystemLaunchpad(initial)
        #expect(hidden.removedIndex == 1)
        #expect(hidden.removedTile != nil)
        #expect(hidden.apps.count == 2)
        #expect(!hidden.apps.contains(where: DockPlistTransform.isSystemLaunchpadTile))

        let restored = DockPlistTransform.restoringSystemLaunchpad(
            hidden.apps,
            savedTile: hidden.removedTile,
            savedIndex: hidden.removedIndex
        )
        #expect(restored.changed)
        #expect(restored.apps.count == 3)
        #expect(DockPlistTransform.isSystemLaunchpadTile(restored.apps[1]))
        #expect(DockPlistTransform.isBenchTile(restored.apps[2], bundleID: benchBundle))

        let duplicateRestore = DockPlistTransform.restoringSystemLaunchpad(
            restored.apps,
            savedTile: hidden.removedTile,
            savedIndex: hidden.removedIndex
        )
        #expect(!duplicateRestore.changed)
    }
}
