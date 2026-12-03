import Foundation
import AppKit
import Testing
@testable import Bench

struct LaunchpadFolderTests {
    @Test func initialLayoutAutoGroupsSystemUtilitiesIntoOtherFolder() {
        let apps = [
            makeApp("Safari", path: "/Applications/Safari.app"),
            makeApp("Terminal", path: "/System/Applications/Utilities/Terminal.app"),
            makeApp("Activity Monitor", path: "/System/Applications/Utilities/Activity Monitor.app"),
            makeApp("Notes", path: "/System/Applications/Notes.app")
        ]

        let pages = LaunchpadLayoutStore.reconcile(
            saved: nil,
            catalog: apps,
            pageSize: 35,
            autoGroupUtilities: true
        )

        #expect(pages.count == 1)
        #expect(pages[0].count == 3)
        if case .folder(let folder) = pages[0][2] {
            #expect(folder.name == LaunchpadLayoutStore.defaultUtilitiesFolderName)
            #expect(folder.apps.map(\.name) == ["Terminal", "Activity Monitor"])
        } else {
            Issue.record("Expected Utilities apps to be grouped into '其他' folder")
        }
    }

    @Test func savedLayoutReconcilesUninstallsNewAppsAndDissolvesSingleAppFolder() {
        let a = makeApp("A")
        let b = makeApp("B")
        let c = makeApp("C")
        let d = makeApp("D")
        let saved = LaunchpadSavedLayout(pages: [[
            .folder(id: "f1", name: "Tools", appIDs: [a.id, "/Applications/Deleted.app"]),
            .app(id: b.id)
        ]])

        let pages = LaunchpadLayoutStore.reconcile(
            saved: saved,
            catalog: [a, b, c, d],
            pageSize: 35,
            autoGroupUtilities: true
        )

        #expect(pages.count == 1)
        #expect(pages[0] == [.app(a), .app(b), .app(c), .app(d)])
    }

    @Test func reorderWithinPageAndAcrossPagesWithOverflow() {
        let apps = (0..<6).map { makeApp("App\($0)") }
        var pages = LaunchpadLayoutStore.reconcile(saved: nil, catalog: apps, pageSize: 4, autoGroupUtilities: false)
        #expect(pages.count == 2)
        #expect(pages[0].count == 4)
        #expect(pages[1].count == 2)

        // Move within page 0: slot 0 -> slot 2
        let movedSame = LaunchpadLayoutStore.moveItem(in: &pages, from: 0, slot: 0, to: 0, slot: 2, pageSize: 4)
        #expect(movedSame)
        #expect(pages[0].map(\.displayName) == ["App1", "App2", "App0", "App3"])

        // Move from page 1 slot 1 -> page 0 slot 0 (cascades App3 onto page 1)
        let movedAcross = LaunchpadLayoutStore.moveItem(in: &pages, from: 1, slot: 1, to: 0, slot: 0, pageSize: 4)
        #expect(movedAcross)
        #expect(pages[0].map(\.displayName) == ["App5", "App1", "App2", "App0"])
        #expect(pages[1].map(\.displayName) == ["App3", "App4"])
    }

    @Test func mergeAppsIntoFolderRenameAndExtractWithAutoDissolve() {
        let a = makeApp("Alpha")
        let b = makeApp("Beta")
        let c = makeApp("Gamma")
        var model = LaunchpadPageModel(apps: [a, b, c], pageSize: 35, width: 1440)

        // Merge Beta (slot 1) onto Alpha (slot 0) -> creates folder [Alpha, Beta]
        let folderID = model.mergeAppIntoSlot(sourcePage: 0, sourceSlot: 1, targetPage: 0, targetSlot: 0)
        #expect(folderID != nil)
        guard let folderID else { return }

        #expect(model.items(on: 0).count == 2)
        #expect(model.folder(id: folderID)?.apps == [a, b])

        // Rename folder
        let renamed = model.renameFolder(id: folderID, name: "常用")
        #expect(renamed)
        #expect(model.folder(id: folderID)?.name == "常用")

        // Drag Gamma (now slot 1) into existing folder (slot 0)
        let mergedAgain = model.mergeAppIntoSlot(sourcePage: 0, sourceSlot: 1, targetPage: 0, targetSlot: 0)
        #expect(mergedAgain == folderID)
        #expect(model.folder(id: folderID)?.apps == [a, b, c])

        // Search still finds apps inside folders as flat items
        model.setQuery("Beta")
        #expect(model.isSearching)
        #expect(model.items(on: 0) == [.app(b)])
        model.setQuery("")

        // Reorder inside folder: move Gamma (2) to index 0
        let reorderedInFolder = model.moveAppWithinFolder(folderID: folderID, from: 2, to: 0)
        #expect(reorderedInFolder)
        #expect(model.folder(id: folderID)?.apps == [c, a, b])

        // Extract Gamma out of folder -> folder keeps [Alpha, Beta]
        let extractedGamma = model.removeAppFromFolder(folderID: folderID, appID: c.id, toPage: 0, slot: 1)
        #expect(extractedGamma)
        #expect(model.folder(id: folderID)?.apps == [a, b])
        #expect(model.items(on: 0).count == 2)

        // Extract Beta out of folder -> only Alpha remains -> folder auto-dissolves!
        let extractedBeta = model.removeAppFromFolder(folderID: folderID, appID: b.id, toPage: 0, slot: 2)
        #expect(extractedBeta)
        #expect(model.folder(id: folderID) == nil)
        #expect(model.items(on: 0) == [.app(a), .app(c), .app(b)])
    }

    @Test func fastShortFlickFlipsPageWhileSlowShortDragSettlesBack() {
        let apps = (0..<70).map { makeApp("App\($0)") }
        var fast = LaunchpadPageModel(apps: apps, pageSize: 35, width: 1440)
        fast.drag(delta: 45) // offset = -45 (< 144pt distance threshold, >= 20pt flick min)
        fast.settle(revision: fast.revision, velocity: -680)
        #expect(fast.page == 1)

        var slow = LaunchpadPageModel(apps: apps, pageSize: 35, width: 1440)
        slow.drag(delta: 45)
        slow.settle(revision: slow.revision, velocity: -120)
        #expect(slow.page == 0)
    }

    @MainActor
    @Test func controllerDragReordersMergesAndExtractsWithoutExclusivityCrash() {
        let apps = [makeApp("One"), makeApp("Two"), makeApp("Three")]
        var persistedCount = 0
        final class StubPresenter: LaunchpadPresenting {
            func show(controller: LaunchpadController, session: UUID, onReady: (Int) -> Void,
                      onInput: @escaping (LaunchpadWindowInput) -> Bool, onDeactivate: @escaping () -> Void) -> Bool {
                onReady(1)
                return true
            }
            func hide(animated: Bool, completion: @escaping () -> Void) { completion() }
            func closeImmediately() {}
        }
        let controller = LaunchpadController(
            enabled: true,
            presenter: StubPresenter(),
            catalog: { apps },
            iconLoader: { _ in NSImage(size: NSSize(width: 32, height: 32)) },
            saveEnabled: { _ in },
            applyPolicy: { _, _ in },
            launchApplication: { _ in },
            schedule: { _, _ in {} },
            clock: { 0 },
            animatePage: { changes, completion in changes(); completion() },
            persistLayout: { _ in persistedCount += 1 }
        )
        controller.show()
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))

        // 1. Drag slot 0 ("One") right across the gap between slot 0 and slot 1:
        //    "Two" must NOT run away before cursor reaches it!
        let slot0 = layout.slots[0].cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY)
        let slot1 = layout.slots[1].cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY)
        let slot2 = layout.slots[2].cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY)
        let icon1 = layout.slots[1].iconFrame.offsetBy(dx: slot1.minX, dy: slot1.minY)
        let hit0 = controller.itemAt(topLeftPoint: CGPoint(x: slot0.midX, y: slot0.midY), layout: layout)
        #expect(hit0?.item == .app(apps[0]))

        controller.beginItemDrag(item: .app(apps[0]), sourceFolderID: nil, at: CGPoint(x: slot0.midX, y: slot0.midY))
        // Move into gap between slot 0 and slot 1 -> no premature swap
        controller.updateItemDrag(to: CGPoint(x: (slot0.maxX + slot1.minX) / 2, y: slot0.midY), layout: layout)
        #expect(controller.pageModel.items(on: 0).map(\.displayName) == ["One", "Two", "Three"])

        // Continue past slot 1 into gap between slot 1 and slot 2 -> reorders after "Two"
        controller.updateItemDrag(to: CGPoint(x: (slot1.maxX + slot2.minX) / 2, y: slot1.midY), layout: layout)
        controller.endItemDrag(at: CGPoint(x: (slot1.maxX + slot2.minX) / 2, y: slot1.midY), layout: layout)
        #expect(controller.pageModel.items(on: 0).map(\.displayName) == ["Two", "One", "Three"])

        // 2. Merge: drag slot 1 ("One") left across gap onto slot 0 ("Two")'s icon -> creates folder
        let icon0 = layout.slots[0].iconFrame.offsetBy(dx: slot0.minX, dy: slot0.minY)
        controller.beginItemDrag(item: .app(apps[0]), sourceFolderID: nil, at: CGPoint(x: slot1.midX, y: slot1.midY))
        controller.updateItemDrag(to: CGPoint(x: (slot0.maxX + slot1.minX) / 2, y: slot1.midY), layout: layout)
        #expect(controller.pageModel.items(on: 0).map(\.displayName) == ["Two", "One", "Three"])
        controller.updateItemDrag(to: CGPoint(x: icon0.midX, y: icon0.midY), layout: layout)
        #expect(controller.dragState.mergeTargetItemID == LaunchpadGridItem.app(apps[1]).id)
        controller.endItemDrag(at: CGPoint(x: icon0.midX, y: icon0.midY), layout: layout)
        _ = icon1

        guard case .folder(let folder) = controller.pageModel.items(on: 0).first else {
            Issue.record("Expected folder after drop on icon center")
            return
        }
        #expect(folder.apps.map(\.name) == ["Two", "One"])

        // 3. Extract out of open folder: drag "One" outside panel bounds -> auto-dissolves folder
        controller.openFolder(folder)
        #expect(controller.openFolderID == folder.id)
        controller.beginItemDrag(item: .app(apps[0]), sourceFolderID: folder.id, at: CGPoint(x: 720, y: 450))
        controller.updateItemDrag(to: CGPoint(x: 20, y: 20), layout: layout)
        controller.endItemDrag(at: CGPoint(x: 20, y: 20), layout: layout)
        #expect(controller.openFolderID == nil)
        #expect(controller.pageModel.folder(id: folder.id) == nil)
        #expect(persistedCount >= 3)
        controller.shutdown()
    }

    @Test func folderPanelGrowsDynamicallyWithAppCount() {
        let size = CGSize(width: 1440, height: 900)
        let base = LaunchpadLayout(size: size)
        let p2 = LaunchpadFolderPanelLayout(containerSize: size, baseLayout: base, appCount: 2)
        let p6 = LaunchpadFolderPanelLayout(containerSize: size, baseLayout: base, appCount: 6)
        let p14 = LaunchpadFolderPanelLayout(containerSize: size, baseLayout: base, appCount: 14)
        let p25 = LaunchpadFolderPanelLayout(containerSize: size, baseLayout: base, appCount: 25)

        #expect(p2.columns == 2 && p2.visibleRows == 1)
        #expect(p6.panelFrame.width > p2.panelFrame.width)
        #expect(p6.panelFrame.height > p2.panelFrame.height)
        #expect(p14.panelFrame.width > p6.panelFrame.width)
        #expect(p14.panelFrame.height > p6.panelFrame.height)
        #expect(p25.panelFrame.width >= p14.panelFrame.width)
        #expect(p25.panelFrame.height >= p14.panelFrame.height)
    }

    private func makeApp(_ name: String, path: String? = nil) -> LaunchpadApp {
        let resolved = path ?? "/Applications/\(name).app"
        return LaunchpadApp(
            id: resolved,
            url: URL(fileURLWithPath: resolved),
            name: name,
            keywords: [name]
        )
    }
}
