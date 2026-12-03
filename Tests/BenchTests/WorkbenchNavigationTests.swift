import Testing
@testable import Bench

struct WorkbenchNavigationTests {
    @Test func settingsMenuKeepsCurrentModuleAnchor() {
        var state = WorkbenchNavigation()
        state.open(.module(.mouse))
        state.open(.settings)
        #expect(state.section == .mouse)
        #expect(state.anchorRevision == 2)
    }

    @Test func entryPointsSelectTheirOwnModule() {
        for initial in SettingsSection.allCases {
            var state = WorkbenchNavigation()
            state.select(initial)
            state.open(.permissions)
            #expect(state.section == .permissions)
            state.open(.shortcuts)
            #expect(state.section == .shortcuts)
            state.open(.module(.clipboard))
            #expect(state.section == .clipboard)
            state.open(.module(.mouse))
            #expect(state.section == .mouse)
            state.open(.module(.windowTiling))
            #expect(state.section == .windowTiling)
            state.open(.module(.battery))
            #expect(state.section == .battery)
        }
    }

    @Test func firstOpenStartsWithClipboard() {
        #expect(WorkbenchNavigation().section == .clipboard)
    }

    @Test func repeatedSelectionIssuesNewAnchorRequestWithoutChangingLayout() {
        var state = WorkbenchNavigation()
        state.select(.mouse)
        let previous = state.anchorRevision
        state.select(.mouse)
        #expect(state.section == .mouse)
        #expect(state.anchorRevision == previous + 1)
        state.returnToSettings()
        #expect(state.anchorRevision == previous + 2)
    }

    @Test func coldMountUsesPersistentSectionAndReturnIssuesFreshRequest() {
        var state = WorkbenchNavigation()
        state.open(.module(.clipboard))
        let mountSnapshot = state
        #expect(mountSnapshot.section == .clipboard)
        #expect(mountSnapshot.anchorRevision == 1)
        state.returnToSettings()
        #expect(state.section == .clipboard)
        #expect(state.anchorRevision == 2)
    }
    @Test func launchpadHasItsOwnSettingsDestinationWithoutChangingTheDefault() {
        var state = WorkbenchNavigation()
        #expect(state.section == .clipboard)
        state.select(.launchpad)
        #expect(state.section == .launchpad)
        state.open(.settings)
        #expect(state.section == .launchpad)
        state.open(.module(.mouse))
        #expect(state.section == .mouse)
        state.select(.launchpad)
        #expect(state.section == .launchpad)
    }

    @Test func generalSelectionMountsGeneralWithoutFallback() {
        var state = WorkbenchNavigation()
        state.select(.mouse)
        state.select(.general)
        #expect(state.section == .general)
        #expect(state.anchorRevision == 2)
    }

    @Test func permissionEntryGoesToTheDedicatedPermissionsPage() {
        for page in SettingsSection.primarySections {
            var state = WorkbenchNavigation()
            state.select(page)
            state.open(.permissions)
            #expect(state.section == .permissions)
            #expect(state.anchorRevision == 2)
        }
    }

}
