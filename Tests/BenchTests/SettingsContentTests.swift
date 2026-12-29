import AppKit
import Testing
import ServiceManagement
@testable import Bench

struct SettingsContentTests {
    @Test(arguments: SettingsSection.allCases)
    func everySelectionMountsOnlyItsModule(selected: SettingsSection) {
        let policy = SettingsContentPolicy(selectedSection: selected)
        #expect(policy.sections == [selected.primarySection])
        #expect(policy.navigationSections == [.launchpad, .clipboard, .capture, .mouse, .windowTiling, .battery, .storage, .general, .permissions, .shortcuts])
        #expect(policy.navigationSections.filter { policy.isSelected($0) } == [selected.primarySection])
    }

    @Test func featureAndSystemGroupsSplitCleanly() {
        #expect(SettingsDirectoryGroup.tools.members == [.launchpad, .clipboard, .capture, .mouse, .windowTiling, .battery, .storage])
        #expect(SettingsDirectoryGroup.system.members == [.general, .permissions, .shortcuts])
        let displayed = SettingsDirectoryGroup.allCases.flatMap(\.members)
        #expect(displayed == SettingsSection.primarySections)
        #expect(Set(displayed).count == displayed.count)
        var nav = WorkbenchNavigation()
        nav.open(.permissions)
        #expect(nav.section == .permissions)
        nav.open(.shortcuts)
        #expect(nav.section == .shortcuts)
    }

    @Test func navigationHasStableUniqueIdentifiers() {
        let policy = SettingsContentPolicy(selectedSection: .general)
        let ids = policy.navigationSections.map(\.id)
        #expect(ids == ["launchpad", "clipboard", "capture", "mouse", "windowTiling", "battery", "storage", "general", "permissions", "shortcuts"])
        #expect(Set(ids).count == ids.count)
    }

    @Test(arguments: SettingsSection.allCases)
    func repeatAndReopenKeepOnlySelectedContent(selected: SettingsSection) {
        var navigation = WorkbenchNavigation()
        navigation.select(selected)
        let revision = navigation.anchorRevision
        navigation.select(selected)
        #expect(navigation.anchorRevision == revision + 1)
        #expect(SettingsContentPolicy(selectedSection: navigation.section).sections == [selected.primarySection])
        navigation.open(.settings)
        #expect(navigation.section == selected.primarySection)
        #expect(navigation.anchorRevision == revision + 2)
        #expect(SettingsContentPolicy(selectedSection: navigation.section).sections == [selected.primarySection])
        navigation.returnToSettings()
        #expect(navigation.section == selected.primarySection)
        #expect(navigation.anchorRevision == revision + 3)
        #expect(SettingsContentPolicy(selectedSection: navigation.section).sections == [selected.primarySection])
    }

    @Test func launchpadSelectionMountsItsOwnPageNotClipboard() {
        let policy = SettingsContentPolicy(selectedSection: .launchpad)
        #expect(policy.sections == [.launchpad])
        #expect(policy.isSelected(.launchpad))
        #expect(!policy.isSelected(.clipboard))
    }

    @Test func appearanceModesMapToExpectedNSAppearance() {
        #expect(AppearanceMode.system.nsAppearance == nil)
        #expect(AppearanceMode.light.nsAppearance?.name == .aqua)
        #expect(AppearanceMode.dark.nsAppearance?.name == .darkAqua)
    }

    @Test func launchAtLoginStatusLabelsAreNonEmpty() {
        let statuses: [LaunchAtLoginStatus] = [.enabled, .requiresApproval, .disabled, .unavailable]
        for status in statuses {
            #expect(!status.label.isEmpty)
        }
    }

    @Test func launchAtLoginResolvesNotFoundInsideApplicationsAsDisabled() {
        #expect(LaunchAtLogin.resolveStatus(serviceStatus: .notFound, bundlePath: "/Applications/Bench Preview.app") == .disabled)
        #expect(LaunchAtLogin.resolveStatus(serviceStatus: .notFound, bundlePath: "/tmp/Bench.app") == .unavailable)
        #expect(LaunchAtLogin.resolveStatus(serviceStatus: .enabled, bundlePath: "/tmp/Bench.app") == .enabled)
        #expect(LaunchAtLogin.resolveStatus(serviceStatus: .requiresApproval, bundlePath: "/Applications/Bench.app") == .requiresApproval)
        #expect(LaunchAtLogin.resolveStatus(serviceStatus: .notRegistered, bundlePath: "/Applications/Bench.app") == .disabled)
    }

    @Test @MainActor func dropdownMenuBuilderOrdersTitlesMarksSelectionAndDispatchesIndex() {
        var pickedIndex: Int?
        let presets = ClipboardCapacity.presets
        let built = BenchDropdownMenuBuilder.makeMenu(
            options: presets,
            selected: 50,
            title: { $0 == ClipboardCapacity.defaultLimit ? "\($0) 条（默认）" : "\($0) 条" },
            minimumWidth: 100
        ) { index in
            pickedIndex = index
        }

        let expectedTitles = ["20 条", "50 条（默认）", "100 条", "200 条", "500 条"]
        #expect(built.menu.items.map(\.title) == expectedTitles)
        #expect(built.menu.items.map(\.state) == [.off, .on, .off, .off, .off])
        #expect(built.menu.minimumWidth == 132)

        let targetItem = built.menu.items[3]
        #expect(targetItem.tag == 3)
        #expect(targetItem.target === built.handler)
        if let action = targetItem.action {
            _ = built.handler.perform(action, with: targetItem)
        }
        #expect(pickedIndex == 3)
    }

    @Test @MainActor func dropdownMenuBuilderHonorsMouseActionsAndWiderMinimumWidth() {
        var pickedIndex: Int?
        let actions = MouseAction.allCases
        let built = BenchDropdownMenuBuilder.makeMenu(
            options: actions,
            selected: .copy,
            title: { $0.title },
            minimumWidth: 164
        ) { index in
            pickedIndex = index
        }

        #expect(built.menu.minimumWidth == 164)
        #expect(built.menu.items.map(\.title) == actions.map(\.title))
        let onIndices = built.menu.items.enumerated().compactMap { $0.element.state == .on ? $0.offset : nil }
        #expect(onIndices == [actions.firstIndex(of: .copy)!])

        let pasteIndex = actions.firstIndex(of: .paste)!
        let pasteItem = built.menu.items[pasteIndex]
        if let action = pasteItem.action {
            _ = built.handler.perform(action, with: pasteItem)
        }
        #expect(pickedIndex == pasteIndex)
    }
}
