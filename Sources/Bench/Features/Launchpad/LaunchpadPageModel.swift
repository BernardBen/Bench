import Foundation

/// Value-only search and paging state. The controller owns animation and scheduling;
/// capture `revision` after a drag and pass it to the delayed settle operation.
struct LaunchpadPageModel {
    static let dragSensitivity: CGFloat = 1.0
    static let internalDragLimitRatio: CGFloat = 0.85
    static let edgeDragLimitRatio: CGFloat = 0.16
    static let edgeResistance: CGFloat = 0.55
    static let settleThresholdRatio: CGFloat = 0.10
    static let minSettleThreshold: CGFloat = 32
    static let flickVelocityThreshold: CGFloat = 420
    static let minFlickOffset: CGFloat = 20

    private(set) var query: String
    private(set) var allApps: [LaunchpadApp]
    private(set) var filteredApps: [LaunchpadApp]
    private(set) var layoutPages: [[LaunchpadGridItem]]
    private(set) var page: Int
    private(set) var offset: CGFloat
    private(set) var width: CGFloat
    private(set) var revision: UInt64

    private let pageSize: Int
    private let autoGroupUtilities: Bool
    private var savedLayout: LaunchpadSavedLayout?
    // Signed input travel, before sensitivity or resistance. Never accumulate the
    // rendered edge offset: equal and opposite input must unwind to zero.
    private var rawDrag: CGFloat = 0

    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(
        apps: [LaunchpadApp] = [],
        pageSize: Int = 35,
        width: CGFloat = 1120,
        savedLayout: LaunchpadSavedLayout? = nil,
        autoGroupUtilities: Bool = false
    ) {
        query = ""
        allApps = apps
        filteredApps = apps
        page = 0
        offset = 0
        self.pageSize = max(1, pageSize)
        self.autoGroupUtilities = autoGroupUtilities
        self.savedLayout = savedLayout
        self.layoutPages = LaunchpadLayoutStore.reconcile(
            saved: savedLayout,
            catalog: apps,
            pageSize: max(1, pageSize),
            autoGroupUtilities: autoGroupUtilities
        )
        self.width = width.isFinite ? max(1, width) : 1120
        revision = 0
    }

    /// Keep one empty page so the page index is always nonnegative.
    var pageCount: Int {
        guard !filteredApps.isEmpty else { return 1 }
        if isSearching {
            return (filteredApps.count - 1) / pageSize + 1
        }
        return max(1, layoutPages.count)
    }

    func items(on index: Int) -> [LaunchpadGridItem] {
        guard index >= 0, index < pageCount else { return [] }
        if isSearching {
            let start = index * pageSize
            guard start < filteredApps.count else { return [] }
            let end = start + min(pageSize, filteredApps.count - start)
            return filteredApps[start..<end].map(LaunchpadGridItem.app)
        }
        guard layoutPages.indices.contains(index) else { return [] }
        return layoutPages[index]
    }

    func apps(on index: Int) -> [LaunchpadApp] {
        items(on: index).flatMap(\.previewApps)
    }

    func folder(id: String) -> LaunchpadFolder? {
        for pageItems in layoutPages {
            for item in pageItems {
                if case .folder(let folder) = item, folder.id == id {
                    return folder
                }
            }
        }
        return nil
    }

    func slotLocation(ofItemID itemID: String) -> (page: Int, slot: Int)? {
        for p in layoutPages.indices {
            if let s = layoutPages[p].firstIndex(where: { $0.id == itemID }) {
                return (p, s)
            }
        }
        return nil
    }

    mutating func setQuery(_ query: String) {
        guard self.query != query else { return }
        invalidateSettle()
        self.query = query
        rebuildFilteredApps()
        page = 0
        clearDrag()
    }

    mutating func replaceApps(_ apps: [LaunchpadApp]) {
        // LaunchpadApp equality compares only ids; names and keywords can change
        // without a catalog identity change, so always refresh the cached search.
        invalidateSettle()
        allApps = apps
        layoutPages = LaunchpadLayoutStore.reconcile(
            saved: savedLayout,
            catalog: apps,
            pageSize: pageSize,
            autoGroupUtilities: autoGroupUtilities
        )
        if savedLayout == nil && autoGroupUtilities && !apps.isEmpty {
            savedLayout = LaunchpadLayoutStore.encode(layoutPages)
        }
        rebuildFilteredApps()
        page = clampedPage(page)
        clearDrag()
    }

    mutating func moveItem(fromPage: Int, slot sourceSlot: Int, toPage: Int, slot destSlot: Int) -> Bool {
        guard !isSearching else { return false }
        let changed = LaunchpadLayoutStore.moveItem(
            in: &layoutPages,
            from: fromPage,
            slot: sourceSlot,
            to: toPage,
            slot: destSlot,
            pageSize: pageSize
        )
        if changed {
            savedLayout = LaunchpadLayoutStore.encode(layoutPages)
            page = clampedPage(page)
        }
        return changed
    }

    mutating func mergeAppIntoSlot(sourcePage: Int, sourceSlot: Int, targetPage: Int, targetSlot: Int) -> String? {
        guard !isSearching else { return nil }
        guard let folderID = LaunchpadLayoutStore.mergeAppIntoSlot(
            in: &layoutPages,
            sourcePage: sourcePage,
            sourceSlot: sourceSlot,
            targetPage: targetPage,
            targetSlot: targetSlot
        ) else { return nil }
        savedLayout = LaunchpadLayoutStore.encode(layoutPages)
        page = clampedPage(page)
        return folderID
    }

    mutating func renameFolder(id: String, name: String) -> Bool {
        let changed = LaunchpadLayoutStore.renameFolder(in: &layoutPages, folderID: id, name: name)
        if changed {
            savedLayout = LaunchpadLayoutStore.encode(layoutPages)
        }
        return changed
    }

    mutating func moveAppWithinFolder(folderID: String, from sourceIndex: Int, to destIndex: Int) -> Bool {
        let changed = LaunchpadLayoutStore.moveAppWithinFolder(
            in: &layoutPages,
            folderID: folderID,
            from: sourceIndex,
            to: destIndex
        )
        if changed {
            savedLayout = LaunchpadLayoutStore.encode(layoutPages)
        }
        return changed
    }

    mutating func removeAppFromFolder(folderID: String, appID: String, toPage: Int, slot: Int) -> Bool {
        let changed = LaunchpadLayoutStore.removeAppFromFolder(
            in: &layoutPages,
            folderID: folderID,
            appID: appID,
            toPage: toPage,
            slot: slot,
            pageSize: pageSize
        )
        if changed {
            savedLayout = LaunchpadLayoutStore.encode(layoutPages)
            page = clampedPage(page)
        }
        return changed
    }

    mutating func setWidth(_ width: CGFloat) {
        guard width.isFinite else { return }
        let width = max(1, width)
        guard self.width != width else { return }
        invalidateSettle()
        self.width = width
        clearDrag()
    }

    mutating func goToPage(_ index: Int) {
        invalidateSettle()
        page = clampedPage(index)
        clearDrag()
    }

    mutating func reset() {
        invalidateSettle()
        query = ""
        filteredApps = allApps
        page = 0
        clearDrag()
    }

    mutating func drag(delta: CGFloat) {
        // Every new drag supersedes scheduled work, even if its input is ignored.
        invalidateSettle()
        guard delta.isFinite, delta != 0, !filteredApps.isEmpty else { return }

        // A power-of-two cap keeps even extreme finite input bounded without
        // overflowing width multiplication. Cap each input too, so an equally
        // extreme reversal unwinds a saturated edge instead of flipping pages.
        let rawScale: CGFloat = 1_048_576
        let rawLimit = min(width, CGFloat.greatestFiniteMagnitude / rawScale) * rawScale
        let travel = min(max(-delta, -rawLimit), rawLimit)
        if travel > 0 {
            rawDrag = rawDrag > rawLimit - travel ? rawLimit : rawDrag + travel
        } else {
            rawDrag = rawDrag < -rawLimit - travel ? -rawLimit : rawDrag + travel
        }

        let atFirstEdge = page == 0 && rawDrag > 0
        let atLastEdge = page == pageCount - 1 && rawDrag < 0
        if atFirstEdge || atLastEdge {
            let limit = width * Self.edgeDragLimitRatio
            let resistedTravel = abs(rawDrag) * Self.dragSensitivity * Self.edgeResistance
            // Equivalent to limit * (1 - 1 / (1 + travel * edgeResistance / limit)),
            // without cancellation near zero or an overflowing travel / limit.
            let displacement = limit * (resistedTravel / (limit + resistedTravel))
            offset = rawDrag < 0 ? -displacement : displacement
        } else {
            let limit = width * Self.internalDragLimitRatio
            let displacement = rawDrag * Self.dragSensitivity
            offset = min(max(displacement, -limit), limit)
            // Inward movement keeps the internal clamp, with no hidden
            // excess travel that would have to be unwound on reversal.
            if displacement > limit {
                rawDrag = limit / Self.dragSensitivity
            } else if displacement < -limit {
                rawDrag = -limit / Self.dragSensitivity
            }
        }
    }

    mutating func settle(revision: UInt64, velocity: CGFloat = 0) {
        guard revision == self.revision else { return }
        invalidateSettle()
        let threshold = max(Self.minSettleThreshold, width * Self.settleThresholdRatio)
        var target = page
        if abs(offset) >= threshold {
            target += offset < 0 ? 1 : -1
        } else if abs(offset) >= Self.minFlickOffset,
                  abs(velocity) >= Self.flickVelocityThreshold,
                  (velocity < 0) == (offset < 0) {
            target += offset < 0 ? 1 : -1
        }
        page = clampedPage(target)
        clearDrag()
    }

    private mutating func clearDrag() {
        rawDrag = 0
        offset = 0
    }

    private func clampedPage(_ index: Int) -> Int {
        min(max(index, 0), pageCount - 1)
    }

    private mutating func rebuildFilteredApps() {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else {
            filteredApps = allApps
            return
        }
        filteredApps = allApps.filter { app in
            app.name.localizedCaseInsensitiveContains(search)
                || app.keywords.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    private mutating func invalidateSettle() {
        revision &+= 1
    }
}
