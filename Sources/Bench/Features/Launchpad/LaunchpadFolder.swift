import Foundation
import CoreGraphics

struct LaunchpadFolder: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var apps: [LaunchpadApp]
}

enum LaunchpadGridItem: Identifiable, Equatable, Sendable {
    case app(LaunchpadApp)
    case folder(LaunchpadFolder)

    var id: String {
        switch self {
        case .app(let app): return "app:\(app.id)"
        case .folder(let folder): return "folder:\(folder.id)"
        }
    }

    var allApps: [LaunchpadApp] {
        switch self {
        case .app(let app): return [app]
        case .folder(let folder): return folder.apps
        }
    }

    var previewApps: [LaunchpadApp] {
        switch self {
        case .app(let app): return [app]
        case .folder(let folder): return Array(folder.apps.prefix(9))
        }
    }

    var displayName: String {
        switch self {
        case .app(let app): return app.name
        case .folder(let folder): return folder.name
        }
    }
}

/// Persisted representation of Launchpad pages and folders.
struct LaunchpadSavedLayout: Codable, Equatable, Sendable {
    enum Entry: Codable, Equatable, Sendable {
        case app(id: String)
        case folder(id: String, name: String, appIDs: [String])
    }

    var version: Int = 1
    var pages: [[Entry]]
}

enum LaunchpadLayoutStore {
    static let fileName = "launchpad-layout.json"
    static let defaultUtilitiesFolderName = "其他"
    static let defaultNewFolderName = "新建文件夹"

    static func load(from url: URL? = nil) -> LaunchpadSavedLayout? {
        let target = url ?? BenchPaths.file(fileName)
        guard let data = try? Data(contentsOf: target) else { return nil }
        return try? JSONDecoder().decode(LaunchpadSavedLayout.self, from: data)
    }

    static func save(_ pages: [[LaunchpadGridItem]], to url: URL? = nil) {
        let layout = encode(pages)
        let target = url ?? BenchPaths.file(fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(layout) else { return }
        try? data.write(to: target, options: .atomic)
    }

    static func encode(_ pages: [[LaunchpadGridItem]]) -> LaunchpadSavedLayout {
        let encodedPages: [[LaunchpadSavedLayout.Entry]] = pages.map { page in
            page.map { item in
                switch item {
                case .app(let app):
                    return .app(id: app.id)
                case .folder(let folder):
                    return .folder(id: folder.id, name: folder.name, appIDs: folder.apps.map(\.id))
                }
            }
        }
        return LaunchpadSavedLayout(version: 1, pages: encodedPages)
    }

    /// Reconciles a saved layout against the live catalog, or creates the initial
    /// layout on first launch (optionally grouping `/System/Applications/Utilities`
    /// into a native-style "其他" folder).
    static func reconcile(
        saved: LaunchpadSavedLayout?,
        catalog: [LaunchpadApp],
        pageSize: Int,
        autoGroupUtilities: Bool
    ) -> [[LaunchpadGridItem]] {
        let limit = max(1, pageSize)
        guard !catalog.isEmpty else { return [[]] }

        if let saved {
            return reconcileSaved(saved, catalog: catalog, pageSize: limit)
        }

        var items: [LaunchpadGridItem] = []
        if autoGroupUtilities {
            var utilityApps: [LaunchpadApp] = []
            var regularApps: [LaunchpadApp] = []
            for app in catalog {
                if isSystemUtility(app) {
                    utilityApps.append(app)
                } else {
                    regularApps.append(app)
                }
            }
            items = regularApps.map(LaunchpadGridItem.app)
            if utilityApps.count >= 2 {
                let folder = LaunchpadFolder(
                    id: "folder-utilities",
                    name: defaultUtilitiesFolderName,
                    apps: utilityApps
                )
                items.append(.folder(folder))
            } else {
                items.append(contentsOf: utilityApps.map(LaunchpadGridItem.app))
            }
        } else {
            items = catalog.map(LaunchpadGridItem.app)
        }

        return chunk(items, pageSize: limit)
    }

    private static func reconcileSaved(
        _ saved: LaunchpadSavedLayout,
        catalog: [LaunchpadApp],
        pageSize: Int
    ) -> [[LaunchpadGridItem]] {
        let appByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        var seenAppIDs = Set<String>()
        var seenFolderIDs = Set<String>()
        var pages: [[LaunchpadGridItem]] = []

        for savedPage in saved.pages {
            var items: [LaunchpadGridItem] = []
            for entry in savedPage {
                switch entry {
                case .app(let id):
                    guard let app = appByID[id], seenAppIDs.insert(id).inserted else { continue }
                    items.append(.app(app))
                case .folder(let id, let name, let appIDs):
                    guard seenFolderIDs.insert(id).inserted else { continue }
                    var folderApps: [LaunchpadApp] = []
                    for appID in appIDs {
                        guard let app = appByID[appID], seenAppIDs.insert(appID).inserted else { continue }
                        folderApps.append(app)
                    }
                    if folderApps.count >= 2 {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let folderName = trimmed.isEmpty ? defaultNewFolderName : trimmed
                        items.append(.folder(LaunchpadFolder(id: id, name: folderName, apps: folderApps)))
                    } else if let sole = folderApps.first {
                        // Dissolve single-app folder back into a top-level app.
                        items.append(.app(sole))
                    }
                }
            }
            if !items.isEmpty {
                pages.append(contentsOf: chunk(items, pageSize: pageSize))
            }
        }

        // Append newly installed apps to the last page, overflowing if full.
        let newApps = catalog.filter { !seenAppIDs.contains($0.id) }
        for app in newApps {
            if pages.isEmpty {
                pages.append([.app(app)])
            } else if pages[pages.count - 1].count < pageSize {
                pages[pages.count - 1].append(.app(app))
            } else {
                pages.append([.app(app)])
            }
        }

        return pages.isEmpty ? [[]] : pages
    }

    /// Moves an item from `(sourcePage, sourceSlot)` to `(destPage, destSlot)`.
    /// Overflows excess items (> `pageSize`) cleanly onto subsequent pages.
    static func moveItem(
        in pages: inout [[LaunchpadGridItem]],
        from sourcePage: Int,
        slot sourceSlot: Int,
        to destPage: Int,
        slot destSlot: Int,
        pageSize: Int
    ) -> Bool {
        let limit = max(1, pageSize)
        guard pages.indices.contains(sourcePage),
              pages[sourcePage].indices.contains(sourceSlot) else { return false }

        let targetPage = max(0, min(destPage, pages.count))
        if sourcePage == targetPage {
            let clampedDest = max(0, min(destSlot, pages[sourcePage].count - 1))
            guard clampedDest != sourceSlot else { return false }
            let item = pages[sourcePage].remove(at: sourceSlot)
            pages[sourcePage].insert(item, at: clampedDest)
            return true
        }

        let item = pages[sourcePage].remove(at: sourceSlot)
        if targetPage == pages.count {
            pages.append([item])
        } else {
            let clampedDest = max(0, min(destSlot, pages[targetPage].count))
            pages[targetPage].insert(item, at: clampedDest)
            // Cascade overflow to subsequent pages if targetPage exceeded pageSize.
            var cursor = targetPage
            while pages[cursor].count > limit {
                let overflow = pages[cursor].removeLast()
                if cursor + 1 >= pages.count {
                    pages.append([overflow])
                } else {
                    pages[cursor + 1].insert(overflow, at: 0)
                }
                cursor += 1
            }
        }

        pages.removeAll(where: \.isEmpty)
        if pages.isEmpty { pages = [[]] }
        return true
    }

    /// Merges a dragged `.app` into another `.app` (creating a new folder) or into
    /// an existing `.folder`. Returns the resulting folder ID on success.
    static func mergeAppIntoSlot(
        in pages: inout [[LaunchpadGridItem]],
        sourcePage: Int,
        sourceSlot: Int,
        targetPage: Int,
        targetSlot: Int,
        newFolderID: String = UUID().uuidString
    ) -> String? {
        guard pages.indices.contains(sourcePage),
              pages[sourcePage].indices.contains(sourceSlot),
              pages.indices.contains(targetPage),
              pages[targetPage].indices.contains(targetSlot),
              !(sourcePage == targetPage && sourceSlot == targetSlot) else { return nil }

        guard case .app(let draggedApp) = pages[sourcePage][sourceSlot] else { return nil }

        let targetItem = pages[targetPage][targetSlot]
        let resultingFolder: LaunchpadFolder
        switch targetItem {
        case .app(let targetApp):
            resultingFolder = LaunchpadFolder(
                id: newFolderID,
                name: defaultNewFolderName,
                apps: [targetApp, draggedApp]
            )
        case .folder(var existing):
            if !existing.apps.contains(where: { $0.id == draggedApp.id }) {
                existing.apps.append(draggedApp)
            }
            resultingFolder = existing
        }

        pages[targetPage][targetSlot] = .folder(resultingFolder)
        pages[sourcePage].remove(at: sourceSlot)
        pages.removeAll(where: \.isEmpty)
        if pages.isEmpty { pages = [[]] }
        return resultingFolder.id
    }

    static func renameFolder(
        in pages: inout [[LaunchpadGridItem]],
        folderID: String,
        name: String
    ) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? defaultNewFolderName : trimmed
        for p in pages.indices {
            for s in pages[p].indices {
                if case .folder(var folder) = pages[p][s], folder.id == folderID {
                    guard folder.name != finalName else { return false }
                    folder.name = finalName
                    pages[p][s] = .folder(folder)
                    return true
                }
            }
        }
        return false
    }

    static func moveAppWithinFolder(
        in pages: inout [[LaunchpadGridItem]],
        folderID: String,
        from sourceIndex: Int,
        to destIndex: Int
    ) -> Bool {
        for p in pages.indices {
            for s in pages[p].indices {
                if case .folder(var folder) = pages[p][s], folder.id == folderID {
                    guard folder.apps.indices.contains(sourceIndex) else { return false }
                    let clampedDest = max(0, min(destIndex, folder.apps.count - 1))
                    guard clampedDest != sourceIndex else { return false }
                    let app = folder.apps.remove(at: sourceIndex)
                    folder.apps.insert(app, at: clampedDest)
                    pages[p][s] = .folder(folder)
                    return true
                }
            }
        }
        return false
    }

    /// Removes an app from a folder and inserts it onto the main grid at `(destPage, destSlot)`.
    /// Automatically dissolves the folder if <= 1 app remains.
    static func removeAppFromFolder(
        in pages: inout [[LaunchpadGridItem]],
        folderID: String,
        appID: String,
        toPage destPage: Int,
        slot destSlot: Int,
        pageSize: Int
    ) -> Bool {
        let limit = max(1, pageSize)
        var extracted: LaunchpadApp?
        for p in pages.indices {
            for s in pages[p].indices {
                if case .folder(var folder) = pages[p][s], folder.id == folderID {
                    guard let idx = folder.apps.firstIndex(where: { $0.id == appID }) else { return false }
                    extracted = folder.apps.remove(at: idx)
                    if folder.apps.count >= 2 {
                        pages[p][s] = .folder(folder)
                    } else if let sole = folder.apps.first {
                        pages[p][s] = .app(sole)
                    } else {
                        pages[p].remove(at: s)
                    }
                    break
                }
            }
            if extracted != nil { break }
        }
        guard let app = extracted else { return false }

        let clampedPage = max(0, min(destPage, max(0, pages.count - 1)))
        if pages.isEmpty {
            pages = [[.app(app)]]
        } else {
            let clampedSlot = max(0, min(destSlot, pages[clampedPage].count))
            pages[clampedPage].insert(.app(app), at: clampedSlot)
            var cursor = clampedPage
            while pages[cursor].count > limit {
                let overflow = pages[cursor].removeLast()
                if cursor + 1 >= pages.count {
                    pages.append([overflow])
                } else {
                    pages[cursor + 1].insert(overflow, at: 0)
                }
                cursor += 1
            }
        }

        pages.removeAll(where: \.isEmpty)
        if pages.isEmpty { pages = [[]] }
        return true
    }

    private static func isSystemUtility(_ app: LaunchpadApp) -> Bool {
        app.url.path.hasPrefix("/System/Applications/Utilities/")
    }

    private static func chunk(_ items: [LaunchpadGridItem], pageSize: Int) -> [[LaunchpadGridItem]] {
        guard !items.isEmpty else { return [[]] }
        var result: [[LaunchpadGridItem]] = []
        var index = 0
        while index < items.count {
            let end = min(index + pageSize, items.count)
            result.append(Array(items[index..<end]))
            index = end
        }
        return result
    }
}

/// High-frequency floating drag state isolated from LaunchpadController so
/// dragging an icon at 120Hz never re-evaluates the underlying Launchpad grid.
@MainActor
final class LaunchpadDragState: ObservableObject {
    @Published var draggedItem: LaunchpadGridItem?
    @Published var sourceFolderID: String?
    @Published var cursorTopLeft: CGPoint = .zero
    @Published var mergeTargetItemID: String?

    var isActive: Bool { draggedItem != nil }

    func reset() {
        draggedItem = nil
        sourceFolderID = nil
        cursorTopLeft = .zero
        mergeTargetItemID = nil
    }
}
