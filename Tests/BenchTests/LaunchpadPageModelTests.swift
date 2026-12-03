import Foundation
import Testing
@testable import Bench

struct LaunchpadPageModelTests {
    @Test func emptyModelHasOneSafePage() {
        let model = LaunchpadPageModel()

        #expect(model.query.isEmpty)
        #expect(model.allApps.isEmpty)
        #expect(model.filteredApps.isEmpty)
        #expect(model.pageCount == 1)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        #expect(model.width == 1120)
        #expect(model.revision == 0)
        #expect(model.apps(on: 0).isEmpty)
    }

    @Test func pagesContainOnlyTheirOwnApps() {
        let apps = makeApps(71)
        let model = LaunchpadPageModel(apps: apps)

        #expect(model.pageCount == 3)
        #expect(model.apps(on: 0) == Array(apps[0..<35]))
        #expect(model.apps(on: 1) == Array(apps[35..<70]))
        #expect(model.apps(on: 2) == [apps[70]])
        #expect(LaunchpadPageModel(apps: makeApps(35)).pageCount == 1)
        #expect(LaunchpadPageModel(apps: makeApps(70)).pageCount == 2)
    }

    @Test func invalidPageReadsReturnEmptyAndNavigationClamps() {
        var model = LaunchpadPageModel(apps: makeApps(71))

        for index in [Int.min, -1, 3, Int.max] {
            #expect(model.apps(on: index).isEmpty)
        }
        model.goToPage(Int.max)
        #expect(model.page == 2)
        model.goToPage(Int.min)
        #expect(model.page == 0)
        model.replaceApps([])
        model.goToPage(Int.max)
        #expect(model.page == 0)
        #expect(model.pageCount >= 0)
    }

    @Test func searchFromPageTwoResetsToTheSingleResultPage() {
        var apps = makeApps(71)
        apps[70] = makeApp(70, name: "Unique Editor")
        var model = LaunchpadPageModel(apps: apps)
        model.goToPage(2)
        model.drag(delta: -200)
        let oldRevision = model.revision

        model.setQuery("unique")

        #expect(model.query == "unique")
        #expect(model.filteredApps == [apps[70]])
        #expect(model.allApps == apps)
        #expect(model.pageCount == 1)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        #expect(model.revision != oldRevision)
        #expect(model.apps(on: 0) == [apps[70]])
        #expect(model.apps(on: 2).isEmpty)
    }

    @Test func zeroResultsAndClearingSearchKeepThePageValid() {
        let apps = makeApps(71)
        var model = LaunchpadPageModel(apps: apps)
        model.goToPage(2)

        model.setQuery("no matching application")

        #expect(model.filteredApps.isEmpty)
        #expect(model.pageCount == 1)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        #expect(model.apps(on: 0).isEmpty)
        model.drag(delta: 1000)
        model.settle(revision: model.revision)
        #expect(model.page == 0)
        #expect(model.offset == 0)

        model.setQuery("")

        #expect(model.filteredApps == apps)
        #expect(model.pageCount == 3)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        #expect(model.apps(on: 0) == Array(apps.prefix(35)))
    }

    @Test func searchUsesLocalizedNamesAndKeywordsCaseInsensitively() {
        let named = makeApp(0, name: "ÉDITEUR de texte")
        let keyword = makeApp(1, name: "终端", keywords: ["Terminal", "Command Line"])
        let other = makeApp(2, name: "Calendar")
        var model = LaunchpadPageModel(apps: [named, keyword, other])

        model.setQuery("  éditeur\n")
        #expect(model.query == "  éditeur\n")
        #expect(model.filteredApps == [named])
        model.setQuery("COMMAND")
        #expect(model.filteredApps == [keyword])
        model.setQuery("终端")
        #expect(model.filteredApps == [keyword])
        model.setQuery(" \n\t ")
        #expect(model.filteredApps == [named, keyword, other])
    }

    @Test func unchangedQueryDoesNotResetPageOrDrag() {
        var model = LaunchpadPageModel(apps: makeApps(71))
        model.setQuery("App")
        model.goToPage(2)
        model.drag(delta: -100)
        let revision = model.revision
        let offset = model.offset

        model.setQuery("App")

        #expect(model.page == 2)
        #expect(model.offset == offset)
        #expect(model.revision == revision)
        #expect(model.filteredApps.count == 71)
    }

    @Test func removingTheLastPagesClampsAndClearsDrag() {
        let apps = makeApps(71)
        var model = LaunchpadPageModel(apps: apps)
        model.goToPage(2)
        model.drag(delta: -200)
        let revision = model.revision

        model.replaceApps(Array(apps.prefix(70)))

        #expect(model.pageCount == 2)
        #expect(model.page == 1)
        #expect(model.offset == 0)
        #expect(model.revision != revision)
        #expect(model.apps(on: 1) == Array(apps[35..<70]))
        model.replaceApps([])
        #expect(model.allApps.isEmpty)
        #expect(model.filteredApps.isEmpty)
        #expect(model.pageCount == 1)
        #expect(model.page == 0)
        #expect(model.offset == 0)
    }

    @Test func replacingCatalogRefreshesSearchEvenWhenIDsAreUnchanged() {
        let original = makeApp(0, name: "Original", keywords: ["legacy"])
        let renamed = makeApp(0, name: "Renamed", keywords: ["modern"])
        var model = LaunchpadPageModel(apps: [original])
        model.setQuery("legacy")
        #expect(model.filteredApps.count == 1)
        #expect(original == renamed)

        model.replaceApps([renamed])

        #expect(model.query == "legacy")
        #expect(model.filteredApps.isEmpty)
        #expect(model.allApps.first?.name == "Renamed")
        model.setQuery("MODERN")
        #expect(model.filteredApps.first?.name == "Renamed")
        model.setQuery("original")
        #expect(model.filteredApps.isEmpty)
    }

    @Test func resetRestoresTheCurrentCatalogAndInitialPage() {
        let apps = makeApps(71)
        var model = LaunchpadPageModel(apps: apps)
        model.setQuery("App")
        model.goToPage(1)
        model.drag(delta: 200)
        let revision = model.revision

        model.reset()

        #expect(model.query.isEmpty)
        #expect(model.allApps == apps)
        #expect(model.filteredApps == apps)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        #expect(model.revision != revision)
        model.replaceApps(Array(apps.prefix(2)))
        model.setQuery("missing")
        model.reset()
        #expect(model.filteredApps == Array(apps.prefix(2)))
    }

    @Test func invalidPageSizesAreSafeAndLargeSizesDoNotOverflow() {
        let apps = makeApps(3)
        for pageSize in [Int.min, -35, 0, 1] {
            let model = LaunchpadPageModel(apps: apps, pageSize: pageSize)
            #expect(model.pageCount == 3)
            #expect(model.apps(on: 2) == [apps[2]])
        }
        let model = LaunchpadPageModel(apps: apps, pageSize: Int.max)
        #expect(model.pageCount == 1)
        #expect(model.apps(on: 0) == apps)
        #expect(model.apps(on: Int.max).isEmpty)
    }

    @Test func nonfiniteWidthsAndDeltasCannotPoisonState() {
        let apps = makeApps(71)
        for value in [CGFloat.nan, CGFloat.infinity, -CGFloat.infinity] {
            let initialized = LaunchpadPageModel(apps: apps, width: value)
            #expect(initialized.width == 1120)
            var model = LaunchpadPageModel(apps: apps, width: 1440)
            model.goToPage(1)
            model.drag(delta: 100)
            let offset = model.offset
            let revision = model.revision

            model.setWidth(value)
            #expect(model.width == 1440)
            #expect(model.offset == offset)
            #expect(model.revision == revision)
            model.drag(delta: value)
            #expect(model.offset == offset)
            #expect(model.offset.isFinite)
            #expect(model.revision != revision)
            model.settle(revision: model.revision)
            #expect(model.offset == 0)
            #expect(model.page == 1)
        }
    }

    @Test func finiteWidthUpdatesClampAndDiscardTheOldDrag() {
        var model = LaunchpadPageModel(apps: makeApps(71), width: -100)
        #expect(model.width == 1)
        #expect(LaunchpadPageModel(width: 0).width == 1)
        model.setWidth(1440)
        model.drag(delta: 200)
        let revision = model.revision

        model.setWidth(1920)

        #expect(model.width == 1920)
        #expect(model.offset == 0)
        #expect(model.revision != revision)
        model.setWidth(0)
        #expect(model.width == 1)
        model.setWidth(-100)
        #expect(model.width == 1)
        model.setWidth(.greatestFiniteMagnitude)
        model.goToPage(1)
        for _ in 0..<3 { model.drag(delta: .greatestFiniteMagnitude) }
        #expect(model.width.isFinite)
        #expect(model.offset.isFinite)
        #expect(abs(model.offset) <= model.width * LaunchpadPageModel.internalDragLimitRatio)
    }

    @Test(arguments: [1440.0, 1920.0])
    func dragPreservesSensitivityAndBoundaryLimits(screenWidth: Double) {
        let width = CGFloat(screenWidth)
        let sensitivity = LaunchpadPageModel.dragSensitivity
        let internalLimit = width * LaunchpadPageModel.internalDragLimitRatio
        let edgeLimit = width * LaunchpadPageModel.edgeDragLimitRatio
        var model = LaunchpadPageModel(apps: makeApps(105), width: width)
        model.goToPage(1)
        model.drag(delta: 10)
        #expect(abs(model.offset - (-10 * sensitivity)) < 0.000001)
        model.drag(delta: 10)
        #expect(abs(model.offset - (-20 * sensitivity)) < 0.000001)
        model.drag(delta: 100_000)
        #expect(model.offset == -internalLimit)
        model.goToPage(1)
        model.drag(delta: -100_000)
        #expect(model.offset == internalLimit)

        model.goToPage(0)
        model.drag(delta: -100_000)
        #expect(model.offset < edgeLimit)
        #expect(model.offset > edgeLimit * 0.99)
        model.settle(revision: model.revision)
        #expect(model.page == 0)
        #expect(model.offset == 0)
        model.goToPage(2)
        model.drag(delta: 100_000)
        #expect(model.offset > -edgeLimit)
        #expect(model.offset < -edgeLimit * 0.99)
        model.settle(revision: model.revision)
        #expect(model.page == 2)
        #expect(model.offset == 0)
    }

    @Test func outwardEdgesAreSignSymmetricWithDecreasingMarginalGain() {
        let width: CGFloat = 1440
        let limit = width * LaunchpadPageModel.edgeDragLimitRatio
        var first = LaunchpadPageModel(apps: makeApps(105), width: width)
        var last = first
        last.goToPage(2)
        var previousOffset: CGFloat = 0
        var previousGain = CGFloat.infinity

        for step in 1...12 {
            first.drag(delta: -25)
            last.drag(delta: 25)

            let raw = CGFloat(step) * 25 * LaunchpadPageModel.dragSensitivity
            let expected = limit * (1 - 1 / (1 + raw * LaunchpadPageModel.edgeResistance / limit))
            let gain = first.offset - previousOffset
            #expect(first.offset == -last.offset)
            #expect(abs(first.offset - expected) < 0.000001)
            #expect(first.offset > 0)
            #expect(first.offset < limit)
            #expect(gain > 0)
            #expect(gain < previousGain)
            previousOffset = first.offset
            previousGain = gain
        }
    }

    @Test(arguments: [1440.0, 1920.0])
    func outwardEdgesApproachButNeverReachThePreviousLimit(screenWidth: Double) {
        let width = CGFloat(screenWidth)
        let limit = width * LaunchpadPageModel.edgeDragLimitRatio
        var first = LaunchpadPageModel(apps: makeApps(105), width: width)
        var last = first
        last.goToPage(2)
        var previousOffset: CGFloat = 0

        let travels: [CGFloat] = [1, 10, 100, 1_000, 100_000, 1_000_000]
        for travel in travels {
            first.drag(delta: -travel)
            last.drag(delta: travel)
            #expect(first.offset > previousOffset)
            #expect(first.offset < limit)
            #expect(first.offset == -last.offset)
            #expect(first.offset.isFinite)
            previousOffset = first.offset
        }
        #expect(first.offset > limit * 0.999)
        first.settle(revision: first.revision)
        last.settle(revision: last.revision)
        #expect(first.page == 0)
        #expect(last.page == 2)
        #expect(first.offset == 0)
        #expect(last.offset == 0)
    }

    @Test(arguments: [0, 2])
    func equalFractionalInputExactlyUnwindsEdgeResistance(edge: Int) {
        let direction: CGFloat = edge == 0 ? -1 : 1
        var model = LaunchpadPageModel(apps: makeApps(105), width: 1440)
        model.goToPage(edge)

        let travels: [CGFloat] = [0.1, 0.125, 0.3, 12.75, 100_000.25]
        for travel in travels {
            model.drag(delta: direction * travel)
            #expect(model.offset != 0)
            model.drag(delta: -direction * travel)
            #expect(model.offset == 0)
            #expect(model.page == edge)
        }

        // Binary fractional input also reverses exactly after multiple events;
        // applying resistance (or sensitivity) back into the accumulator drifts.
        for _ in 0..<17 { model.drag(delta: direction * 0.125) }
        for _ in 0..<17 { model.drag(delta: -direction * 0.125) }
        #expect(model.offset == 0)
        model.settle(revision: model.revision)
        #expect(model.page == edge)
    }

    @Test(arguments: [0, 2])
    func crossingBackFromAnEdgeUsesTheNormalInternalClamp(edge: Int) {
        let direction: CGFloat = edge == 0 ? -1 : 1
        let width: CGFloat = 1440
        var model = LaunchpadPageModel(apps: makeApps(105), width: width)
        model.goToPage(edge)
        model.drag(delta: direction * 100.25)
        model.drag(delta: -direction * 110.25)

        let sensitivity = LaunchpadPageModel.dragSensitivity
        let internalLimit = width * LaunchpadPageModel.internalDragLimitRatio
        #expect(abs(model.offset - direction * 10 * sensitivity) < 0.000001)
        model.drag(delta: -direction * 100_000)
        #expect(model.offset == direction * internalLimit)
        // The internal clamp still discards excess travel.
        model.drag(delta: direction * 10)
        #expect(abs(model.offset - direction * (internalLimit - 10 * sensitivity)) < 0.000001)
        model.settle(revision: model.revision)
        #expect(model.page == 1)
        #expect(model.offset == 0)
    }

    @Test(arguments: ["search", "catalog", "width", "page", "reset", "settle"])
    func stateChangesDiscardRawEdgeTravel(change: String) {
        let apps = makeApps(105)
        var model = LaunchpadPageModel(apps: apps, width: 1440)
        var fresh = model
        model.drag(delta: -123.25)
        let staleRevision = model.revision
        #expect(model.offset > 0)

        switch change {
        case "search":
            model.setQuery("App")
            fresh.setQuery("App")
        case "catalog":
            model.replaceApps(apps)
            fresh.replaceApps(apps)
        case "width":
            model.setWidth(1920)
            fresh.setWidth(1920)
        case "page":
            model.goToPage(0)
            fresh.goToPage(0)
        case "reset":
            model.reset()
            fresh.reset()
        default:
            model.settle(revision: model.revision)
            fresh.settle(revision: fresh.revision)
        }

        #expect(model.offset == 0)
        #expect(model.revision != staleRevision)
        model.drag(delta: -0.125)
        fresh.drag(delta: -0.125)
        #expect(model.offset == fresh.offset)
        model.drag(delta: 0.125)
        #expect(model.offset == 0)
    }

    @Test func unchangedStateAndStaleSettlePreserveRawEdgeTravel() {
        var model = LaunchpadPageModel(apps: makeApps(105), width: 1440)
        model.setQuery("App")
        model.drag(delta: -12.375)
        let staleRevision = model.revision
        model.drag(delta: -0.125)
        let revision = model.revision
        let offset = model.offset

        model.setQuery("App")
        model.setWidth(1440)
        model.setWidth(.infinity)
        model.settle(revision: staleRevision)
        #expect(model.offset == offset)
        #expect(model.revision == revision)
        model.drag(delta: 12.5)
        #expect(model.offset == 0)
        model.settle(revision: model.revision)
        #expect(model.page == 0)
    }

    @Test func ignoredEdgeDeltasInvalidateSettleWithoutDiscardingRawTravel() {
        var model = LaunchpadPageModel(apps: makeApps(105), width: 1440)
        model.drag(delta: -12.5)
        let offset = model.offset

        let ignoredDeltas: [CGFloat] = [0, .nan, .infinity, -.infinity]
        for delta in ignoredDeltas {
            let staleRevision = model.revision
            model.drag(delta: delta)
            #expect(model.revision != staleRevision)
            #expect(model.offset == offset)
            let revision = model.revision
            model.settle(revision: staleRevision)
            #expect(model.revision == revision)
            #expect(model.offset == offset)
        }
        model.drag(delta: 12.5)
        #expect(model.offset == 0)
    }

    @Test(arguments: [1.0, 1440.0, Double.greatestFiniteMagnitude])
    func extremeFiniteEdgeInputStaysBoundedAndCannotFlipPages(screenWidth: Double) {
        let width = CGFloat(screenWidth)
        let limit = width * LaunchpadPageModel.edgeDragLimitRatio
        let extreme = CGFloat.greatestFiniteMagnitude

        for edge in [0, 2] {
            let direction: CGFloat = edge == 0 ? -1 : 1
            var model = LaunchpadPageModel(apps: makeApps(105), width: width)
            model.goToPage(edge)
            model.drag(delta: direction * extreme)
            let saturatedOffset = model.offset
            #expect(saturatedOffset.isFinite)
            #expect(saturatedOffset * direction < 0)
            #expect(abs(saturatedOffset) > 0)
            #expect(abs(saturatedOffset) < limit)
            if width < 1_000_000 {
                #expect(abs(saturatedOffset) > limit * 0.999)
            }

            for _ in 0..<8 { model.drag(delta: direction * extreme) }
            #expect(model.offset == saturatedOffset)
            #expect(model.offset.isFinite)
            var settled = model
            settled.settle(revision: settled.revision)
            #expect(settled.page == edge)
            #expect(settled.offset == 0)

            // Capping a finite extreme must not leave Infinity in raw travel or
            // let the equally extreme reversal overshoot into an internal page.
            model.drag(delta: -direction * extreme)
            #expect(model.offset == 0)
            model.settle(revision: model.revision)
            #expect(model.page == edge)
            #expect(model.offset == 0)
            model.drag(delta: direction * 0.125)
            #expect(model.offset.isFinite)
            #expect(model.offset != 0)
            model.drag(delta: -direction * 0.125)
            #expect(model.offset == 0)
        }
    }

    @Test(arguments: [1440.0, 1920.0])
    func settleUsesTenPercentThresholdAndMovesAtMostOnePage(screenWidth: Double) {
        let width = CGFloat(screenWidth)
        let sensitivity = LaunchpadPageModel.dragSensitivity
        var model = LaunchpadPageModel(apps: makeApps(140), width: width)
        model.goToPage(1)
        model.drag(delta: (width * 0.10 - 1) / sensitivity)
        model.settle(revision: model.revision)
        #expect(model.page == 1)
        #expect(model.offset == 0)
        model.drag(delta: (width * 0.10 + 1) / sensitivity)
        model.settle(revision: model.revision)
        #expect(model.page == 2)
        #expect(model.offset == 0)
        model.drag(delta: -100_000)
        model.settle(revision: model.revision)
        #expect(model.page == 1)
        #expect(model.offset == 0)
    }

    @Test func settleHasAMinimumThirtyTwoPointThreshold() {
        let sensitivity = LaunchpadPageModel.dragSensitivity
        var model = LaunchpadPageModel(apps: makeApps(105), width: 200)
        model.goToPage(1)
        model.drag(delta: 31 / sensitivity)
        model.settle(revision: model.revision)
        #expect(model.page == 1)
        model.drag(delta: 33 / sensitivity)
        model.settle(revision: model.revision)
        #expect(model.page == 2)
        #expect(model.offset == 0)
    }

    @Test func singleNonEmptyPageRubberBandsInBothDirectionsAndSettlesAtZero() {
        var model = LaunchpadPageModel(apps: makeApps(10), width: 1440)
        #expect(model.pageCount == 1)
        model.drag(delta: -120)
        #expect(model.offset > 0)
        #expect(model.offset < 1440 * LaunchpadPageModel.edgeDragLimitRatio)
        model.settle(revision: model.revision)
        #expect(model.page == 0)
        #expect(model.offset == 0)

        model.drag(delta: 120)
        #expect(model.offset < 0)
        #expect(abs(model.offset) < 1440 * LaunchpadPageModel.edgeDragLimitRatio)
        model.settle(revision: model.revision)
        #expect(model.page == 0)
        #expect(model.offset == 0)
    }

    @Test(arguments: ["search", "catalog", "width", "page", "reset"])
    func stateChangesInvalidatePendingSettle(change: String) {
        var model = LaunchpadPageModel(apps: makeApps(105))
        model.goToPage(1)
        model.drag(delta: 300)
        let staleRevision = model.revision

        switch change {
        case "search": model.setQuery("App")
        case "catalog": model.replaceApps(makeApps(71))
        case "width": model.setWidth(1920)
        case "page": model.goToPage(2)
        default: model.reset()
        }
        #expect(model.revision != staleRevision)
        // A new live drag makes an incorrectly accepted old settle observable.
        model.drag(delta: 300)
        let page = model.page
        let offset = model.offset
        let revision = model.revision

        model.settle(revision: staleRevision)

        #expect(model.page == page)
        #expect(model.offset == offset)
        #expect(model.revision == revision)
    }

    @Test func newDragInvalidatesOldSettleAndCurrentSettleStillWorks() {
        var model = LaunchpadPageModel(apps: makeApps(105))
        model.goToPage(1)
        model.drag(delta: 100)
        let staleRevision = model.revision
        model.drag(delta: 100)
        let liveRevision = model.revision
        let offset = model.offset
        #expect(liveRevision != staleRevision)

        model.settle(revision: staleRevision)

        #expect(model.page == 1)
        #expect(model.offset == offset)
        #expect(model.revision == liveRevision)
        model.settle(revision: liveRevision)
        #expect(model.page == 2)
        #expect(model.offset == 0)
        let settledRevision = model.revision
        model.settle(revision: liveRevision)
        #expect(model.page == 2)
        #expect(model.revision == settledRevision)
    }

    @Test func zeroDeltaStillInvalidatesAnOlderDrag() {
        var model = LaunchpadPageModel(apps: makeApps(71))
        model.drag(delta: 200)
        let staleRevision = model.revision
        let offset = model.offset

        model.drag(delta: 0)
        model.settle(revision: staleRevision)

        #expect(model.revision != staleRevision)
        #expect(model.offset == offset)
        #expect(model.page == 0)
    }

    @Test func springDriverInterpolatesSmoothlyAndConvergesToTarget() {
        let start = LaunchpadSpringDriver.evaluate(
            elapsed: 0, from: 0, target: -1440, initialVelocity: -900, omega: 13.5, dampingRatio: 0.88
        )
        #expect(abs(start.position - 0) < 0.01)

        let early = LaunchpadSpringDriver.evaluate(
            elapsed: 0.08, from: 0, target: -1440, initialVelocity: -900, omega: 13.5, dampingRatio: 0.88
        )
        let mid = LaunchpadSpringDriver.evaluate(
            elapsed: 0.20, from: 0, target: -1440, initialVelocity: -900, omega: 13.5, dampingRatio: 0.88
        )
        let settled = LaunchpadSpringDriver.evaluate(
            elapsed: 0.65, from: 0, target: -1440, initialVelocity: -900, omega: 13.5, dampingRatio: 0.88
        )

        #expect(early.position < -100 && early.position > -1100)
        #expect(mid.position < early.position)
        #expect(abs(settled.position - (-1440)) < 2.0)
        #expect(settled.position.isFinite && settled.velocity.isFinite)
    }

    private func makeApps(_ count: Int) -> [LaunchpadApp] {
        (0..<count).map { makeApp($0) }
    }

    private func makeApp(
        _ index: Int,
        name: String? = nil,
        keywords: [String] = []
    ) -> LaunchpadApp {
        let id = "launchpad-test-\(index)"
        return LaunchpadApp(
            id: id,
            url: URL(fileURLWithPath: "/__launchpad_test_catalog__/\(id).app"),
            name: name ?? "App \(index)",
            keywords: keywords
        )
    }
}
