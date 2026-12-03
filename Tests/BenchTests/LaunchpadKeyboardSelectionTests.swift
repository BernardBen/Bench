import Foundation
import Testing
@testable import Bench

struct LaunchpadKeyboardSelectionTests {
    @Test func startsUnselectedAndResetIsIdempotent() {
        let apps = makeApps(3)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.selectedID == nil)
        selection.reset()
        #expect(selection.selectedID == nil)

        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 0))
        #expect(selection.selectedID == apps[0].id)
        selection.reset()
        selection.reset()
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 124, apps: apps, page: 0) == .passThrough)
    }

    @Test(arguments: [UInt16(123), 124])
    func horizontalArrowsPreserveNativeCaretUntilSelection(keyCode: UInt16) {
        let apps = makeApps(106)
        var selection = LaunchpadKeyboardSelection()

        #expect(selection.handle(keyCode: keyCode, apps: apps, page: 2) == .passThrough)
        #expect(selection.selectedID == nil)
    }

    @Test(arguments: [UInt16(125), 126])
    func firstVerticalArrowSelectsFirstAppOnThirdPage(keyCode: UInt16) {
        let apps = makeApps(106)
        var selection = LaunchpadKeyboardSelection()

        #expect(selection.handle(keyCode: keyCode, apps: apps, page: 2) == .select(index: 70))
        #expect(selection.selectedID == apps[70].id)
    }

    @Test func arrowsMoveGloballyAcrossRowsAndPages() {
        let apps = makeApps(71)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 34, pageSize: 1) == .select(index: 34))

        #expect(selection.handle(keyCode: 124, apps: apps, page: 0) == .select(index: 35))
        #expect(selection.selectedID == apps[35].id)
        #expect(selection.handle(keyCode: 123, apps: apps, page: 1) == .select(index: 34))
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 41))
        #expect(selection.handle(keyCode: 126, apps: apps, page: 1) == .select(index: 34))
        #expect(selection.selectedID == apps[34].id)
    }

    @Test func arrowsClampAtGlobalEndpointsWithoutWrapping() {
        let apps = makeApps(10)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 0))
        for keyCode in [UInt16(123), 126, 123, 126] {
            #expect(selection.handle(keyCode: keyCode, apps: apps, page: 0) == .select(index: 0))
            #expect(selection.selectedID == apps[0].id)
        }

        selection.reset()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 9, pageSize: 1) == .select(index: 9))
        for keyCode in [UInt16(124), 125, 124, 125] {
            #expect(selection.handle(keyCode: keyCode, apps: apps, page: 0) == .select(index: 9))
            #expect(selection.selectedID == apps[9].id)
        }
    }

    @Test func verticalMovementClampsToLastAppInIncompleteRow() {
        let apps = makeApps(10)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 6, pageSize: 1) == .select(index: 6))

        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 9))
        #expect(selection.selectedID == apps[9].id)
        #expect(selection.handle(keyCode: 126, apps: apps, page: 0) == .select(index: 2))
        #expect(selection.handle(keyCode: 126, apps: apps, page: 0) == .select(index: 0))
    }

    @Test(arguments: [UInt16(36), 76])
    func returnOpensSelectedAppRatherThanFirstAppOnSuppliedPage(keyCode: UInt16) {
        let apps = makeApps(71)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 1) == .select(index: 35))
        #expect(selection.handle(keyCode: 124, apps: apps, page: 1) == .select(index: 36))

        #expect(selection.handle(keyCode: keyCode, apps: apps, page: 2) == .open(index: 36))
        #expect(selection.selectedID == apps[36].id)
    }

    @Test(arguments: [UInt16(36), 76])
    func returnWithoutSelectionOpensFirstAppOnCurrentPage(keyCode: UInt16) {
        let apps = makeApps(106)
        var selection = LaunchpadKeyboardSelection()

        #expect(selection.handle(keyCode: keyCode, apps: apps, page: 2) == .open(index: 70))
        #expect(selection.selectedID == apps[70].id)
    }

    @Test func changedNameSearchResetsSelectionEvenIfSelectedAppStillMatches() {
        let apps = [makeApp(0, name: "Text Editor"), makeApp(1, name: "Terminal"),
                    makeApp(2, name: "Photo Editor"), makeApp(3, name: "Notes")]
        var pages = LaunchpadPageModel(apps: apps)
        var selection = LaunchpadKeyboardSelection()
        pages.setQuery("editor")
        #expect(pages.filteredApps == [apps[0], apps[2]])
        #expect(selection.handle(keyCode: 125, apps: pages.filteredApps, page: pages.page) == .select(index: 0))
        #expect(selection.handle(keyCode: 124, apps: pages.filteredApps, page: pages.page) == .select(index: 1))
        #expect(selection.selectedID == apps[2].id)

        pages.setQuery("photo")
        selection.reset() // The controller's query observer owns this reset.
        #expect(pages.filteredApps == [apps[2]])
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 123, apps: pages.filteredApps, page: pages.page) == .passThrough)
        #expect(selection.handle(keyCode: 36, apps: pages.filteredApps, page: pages.page) == .open(index: 0))
        #expect(selection.selectedID == apps[2].id)

        pages.setQuery("notes")
        selection.reset()
        #expect(pages.filteredApps == [apps[3]])
        #expect(selection.handle(keyCode: 125, apps: pages.filteredApps, page: pages.page) == .select(index: 0))
        #expect(selection.selectedID == apps[3].id)
        pages.setQuery("")
        selection.reset()
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 36, apps: pages.filteredApps, page: pages.page) == .open(index: 0))
        #expect(selection.selectedID == apps[0].id)
    }

    @Test(arguments: [UInt16(0), 48, 51, 53, .max])
    func nativeKeysIncludingEscapeDoNotResetOrReconcileSelection(keyCode: UInt16) {
        let apps = makeApps(2)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: keyCode, apps: apps, page: 0) == .passThrough)
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 0))

        #expect(selection.handle(keyCode: keyCode, apps: [], page: .max) == .passThrough)
        #expect(selection.selectedID == apps[0].id)
    }

    @Test(arguments: [UInt16(123), 124, 125, 126, 36, 76, 0, 53])
    func markedTextAndEditingModifiersPassThroughWithoutAnyMutation(keyCode: UInt16) {
        let apps = makeApps(2)
        for (markedText, modifiers) in [(true, false), (false, true), (true, true)] {
            var selection = LaunchpadKeyboardSelection()
            #expect(selection.handle(
                keyCode: keyCode, apps: apps, page: 0,
                hasMarkedText: markedText, hasEditingModifiers: modifiers
            ) == .passThrough)
            #expect(selection.selectedID == nil)
            #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 0))

            // Even stale identity must survive while native editing owns the key.
            #expect(selection.handle(
                keyCode: keyCode, apps: [], page: .max, pageSize: .min, columns: .max,
                hasMarkedText: markedText, hasEditingModifiers: modifiers
            ) == .passThrough)
            #expect(selection.selectedID == apps[0].id)
        }
    }

    @Test(arguments: [UInt16(123), 124, 125, 126, 36, 76])
    func emptyResultsPassThroughAndClearAStaleSelection(keyCode: UInt16) {
        let apps = makeApps(1)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: keyCode, apps: [], page: .max) == .passThrough)
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0) == .select(index: 0))

        #expect(selection.handle(keyCode: keyCode, apps: [], page: .min) == .passThrough)
        #expect(selection.selectedID == nil)
    }

    @Test func reconciliationKeepsIdentityAcrossReorderingAndRenaming() {
        let apps = makeApps(3)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 1, pageSize: 1) == .select(index: 1))
        let reordered = [makeApp(1, name: "Renamed App"), apps[2], apps[0]]

        selection.reconcile(apps: reordered)
        #expect(selection.selectedID == apps[1].id)
        #expect(selection.handle(keyCode: 36, apps: reordered, page: 0) == .open(index: 0))
        #expect(selection.handle(keyCode: 124, apps: reordered, page: 0) == .select(index: 1))
        #expect(selection.selectedID == apps[2].id)
    }

    @Test func reconciliationClearsRemovedIdentityRatherThanMatchingItsName() {
        let original = makeApp(0, name: "Same Display Name")
        let replacement = makeApp(1, name: "Same Display Name")
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: [original], page: 0) == .select(index: 0))

        selection.reconcile(apps: [replacement])
        #expect(selection.selectedID == nil)
        #expect(selection.handle(keyCode: 36, apps: [replacement], page: 0) == .open(index: 0))
        #expect(selection.selectedID == replacement.id)
        selection.reconcile(apps: [])
        #expect(selection.selectedID == nil)
        selection.reconcile(apps: [original])
        #expect(selection.selectedID == nil)
    }

    @Test(arguments: [UInt16(123), 124, 125, 126, 36, 76])
    func recognizedKeysReconcileStaleIdentityBeforeChoosingATarget(keyCode: UInt16) {
        let original = makeApp(0)
        let replacements = [makeApp(1), makeApp(2)]
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: [original], page: 0) == .select(index: 0))

        let outcome = selection.handle(keyCode: keyCode, apps: replacements, page: 1, pageSize: 1)
        switch keyCode {
        case 123, 124:
            #expect(outcome == .passThrough)
            #expect(selection.selectedID == nil)
        case 36, 76:
            #expect(outcome == .open(index: 1))
            #expect(selection.selectedID == replacements[1].id)
        default:
            #expect(outcome == .select(index: 1))
            #expect(selection.selectedID == replacements[1].id)
        }
    }

    @Test(arguments: [UInt16(125), 126, 36, 76])
    func hostilePagesAndPageSizesClampBeforeMultiplication(keyCode: UInt16) {
        let apps = makeApps(71)
        let cases: [(page: Int, size: Int, index: Int)] = [
            (.min, .min, 0), (.min, 35, 0), (-1, 35, 0),
            (.max, .min, 70), (.max, -35, 70), (.max, 0, 70), (.max, 1, 70),
            (.max, 35, 70), (.max, 36, 36), (.max, .max / 2, 0), (.max, .max, 0),
            (1, .max, 0), (1, 36, 36), (2, 35, 70), (3, 35, 70)
        ]
        for testCase in cases {
            var selection = LaunchpadKeyboardSelection()
            let expected: LaunchpadKeyboardSelection.Outcome = keyCode == 36 || keyCode == 76
                ? .open(index: testCase.index) : .select(index: testCase.index)
            #expect(selection.handle(
                keyCode: keyCode, apps: apps, page: testCase.page,
                pageSize: testCase.size, columns: .max
            ) == expected)
            #expect(selection.selectedID == apps[testCase.index].id)
        }
    }

    @Test(arguments: [Int.min, -7, 0, 1])
    func nonpositiveColumnCountsUseOneColumn(columns: Int) {
        let apps = makeApps(3)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 1, pageSize: 1) == .select(index: 1))

        #expect(selection.handle(keyCode: 126, apps: apps, page: 0, columns: columns) == .select(index: 0))
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0, columns: columns) == .select(index: 1))
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0, columns: columns) == .select(index: 2))
        #expect(selection.handle(keyCode: 125, apps: apps, page: 0, columns: columns) == .select(index: 2))
    }

    @Test func hugeColumnCountSaturatesWithoutOverflowingFromANonzeroIndex() {
        let apps = makeApps(3)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: 1, pageSize: 1) == .select(index: 1))

        #expect(selection.handle(keyCode: 125, apps: apps, page: .max, columns: .max) == .select(index: 2))
        #expect(selection.handle(keyCode: 125, apps: apps, page: .max, columns: .max) == .select(index: 2))
        #expect(selection.handle(keyCode: 126, apps: apps, page: .min, columns: .max) == .select(index: 0))
        #expect(selection.handle(keyCode: 126, apps: apps, page: .min, columns: .max) == .select(index: 0))
    }

    @Test func aSingleAppNeverMovesOutOfBounds() {
        let apps = makeApps(1)
        var selection = LaunchpadKeyboardSelection()
        #expect(selection.handle(keyCode: 125, apps: apps, page: .max) == .select(index: 0))
        for keyCode in [UInt16(123), 124, 125, 126] {
            #expect(selection.handle(
                keyCode: keyCode, apps: apps, page: .min, pageSize: .min, columns: .max
            ) == .select(index: 0))
        }
        #expect(selection.handle(keyCode: 36, apps: apps, page: .max) == .open(index: 0))
        #expect(selection.selectedID == apps[0].id)
    }

    private func makeApps(_ count: Int) -> [LaunchpadApp] {
        (0..<count).map { makeApp($0) }
    }

    private func makeApp(_ index: Int, name: String? = nil) -> LaunchpadApp {
        let id = "launchpad-keyboard-test-\(index)"
        return LaunchpadApp(
            id: id,
            url: URL(fileURLWithPath: "/__launchpad_keyboard_test_catalog__/\(id).app"),
            name: name ?? "App \(index)",
            keywords: []
        )
    }
}
