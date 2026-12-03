import AppKit
import Foundation

/// Bench itself always runs as an accessory (menu-bar) app with no Dock icon
/// or running dot. A Dock Launchpad icon is provided instead by a standalone
/// zero-overhead helper bundle (`~/Applications/启动台.app`) registered in
/// `com.apple.dock` only when the user explicitly turns it on in Settings.
enum DockIntegration {
    static let launchpadDockIconName = "BenchLaunchpad"

    static var hasSystemLaunchpad: Bool {
        FileManager.default.fileExists(atPath: "/System/Applications/Launchpad.app")
    }

    static func isDockLaunchpadVisible(launchpadEnabled: Bool, dockVisible: Bool) -> Bool {
        launchpadEnabled && dockVisible
    }

    static func activationPolicy(launchpadEnabled: Bool,
                                 dockVisible: Bool = false,
                                 systemLaunchpadAvailable: Bool) -> NSApplication.ActivationPolicy {
        .accessory
    }

    @MainActor
    static func apply(launchpadEnabled: Bool) {
        reconcile(launchpadEnabled: launchpadEnabled, dockVisible: Defaults.launchpadDockVisible)
    }

    @MainActor
    static func reconcile(launchpadEnabled: Bool,
                          dockVisible: Bool,
                          systemLaunchpadAvailable: Bool = DockIntegration.hasSystemLaunchpad,
                          current: @MainActor () -> NSApplication.ActivationPolicy = { NSApp?.activationPolicy() ?? .accessory },
                          set: @MainActor (NSApplication.ActivationPolicy) -> Void = { _ = NSApp?.setActivationPolicy($0) },
                          applyTile: (@MainActor (Bool) -> Void)? = nil,
                          tileIconAvailable: Bool = Bundle.main.path(forResource: launchpadDockIconName, ofType: "icns") != nil) {
        let desired = activationPolicy(launchpadEnabled: launchpadEnabled,
                                       dockVisible: dockVisible,
                                       systemLaunchpadAvailable: systemLaunchpadAvailable)
        if current() != desired { set(desired) }
        if let applyTile {
            applyTile(false)
        } else {
            applyTileToApp(showLaunchpadIcon: false)
        }
    }

    @MainActor
    static func setDockLaunchpad(visible: Bool,
                                 iconPath: String? = Bundle.main.path(forResource: launchpadDockIconName, ofType: "icns"),
                                 current: @MainActor () -> NSApplication.ActivationPolicy = { NSApp?.activationPolicy() ?? .accessory },
                                 set: @MainActor (NSApplication.ActivationPolicy) -> Void = { _ = NSApp?.setActivationPolicy($0) },
                                 applyTile: @MainActor (Bool) -> Void = { DockIntegration.applyTileToApp(showLaunchpadIcon: $0) }) {
        if current() != .accessory { set(.accessory) }
        applyTile(false)
    }

    @MainActor
    static func applyTileToApp(showLaunchpadIcon: Bool) {
        guard let app = NSApp else { return }
        app.dockTile.badgeLabel = nil
        if app.dockTile.contentView is LaunchpadDockTileView {
            app.dockTile.contentView = nil
        }
    }
}

final class LaunchpadDockTileView: NSView {
    private let image: NSImage

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        self.image = NSImage()
        super.init(coder: coder)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let size = bounds.size
        let iconSize = min(size.width, size.height) * 0.92
        let rect = CGRect(x: (size.width - iconSize) / 2, y: (size.height - iconSize) / 2,
                          width: iconSize, height: iconSize)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        context.restoreGState()
    }
}

// MARK: - Pure Dock Plist Transformations

enum DockPlistTransform {
    static let systemLaunchpadBundleID = "com.apple.launchpad.launcher"
    static let systemLaunchpadURL = URL(fileURLWithPath: "/System/Applications/Launchpad.app", isDirectory: true)

    static func isBenchTile(_ item: [String: Any], bundleID: String) -> Bool {
        guard let tileData = item["tile-data"] as? [String: Any] else { return false }
        if let id = tileData["bundle-identifier"] as? String, id == bundleID {
            return true
        }
        return false
    }

    static func isSystemLaunchpadTile(_ item: [String: Any]) -> Bool {
        guard let tileData = item["tile-data"] as? [String: Any] else { return false }
        if let id = tileData["bundle-identifier"] as? String, id == systemLaunchpadBundleID {
            return true
        }
        if let fileData = tileData["file-data"] as? [String: Any],
           let urlString = fileData["_CFURLString"] as? String {
            return urlString.hasSuffix("/System/Applications/Launchpad.app/")
                || urlString.hasSuffix("/System/Applications/Launchpad.app")
        }
        return false
    }

    static func makeTile(appURL: URL, label: String, bundleID: String) -> [String: Any] {
        var urlString = appURL.absoluteString
        if !urlString.hasSuffix("/") { urlString += "/" }
        return [
            "tile-type": "file-tile",
            "tile-data": [
                "bundle-identifier": bundleID,
                "file-data": [
                    "_CFURLString": urlString,
                    "_CFURLStringType": 15
                ],
                "file-label": label,
                "file-type": 41
            ] as [String: Any]
        ]
    }

    static func addingBenchTile(
        _ apps: [[String: Any]],
        tile: [String: Any],
        bundleID: String,
        fallbackIndex: Int
    ) -> (apps: [[String: Any]], changed: Bool) {
        if apps.contains(where: { isBenchTile($0, bundleID: bundleID) }) {
            return (apps, false)
        }
        var updated = apps
        let insertIndex: Int
        if let sysIdx = updated.firstIndex(where: isSystemLaunchpadTile) {
            insertIndex = sysIdx + 1
        } else {
            insertIndex = min(max(0, fallbackIndex), updated.count)
        }
        updated.insert(tile, at: insertIndex)
        return (updated, true)
    }

    static func removingBenchTile(
        _ apps: [[String: Any]],
        bundleID: String
    ) -> (apps: [[String: Any]], changed: Bool) {
        let updated = apps.filter { !isBenchTile($0, bundleID: bundleID) }
        return (updated, updated.count != apps.count)
    }

    static func hidingSystemLaunchpad(
        _ apps: [[String: Any]]
    ) -> (apps: [[String: Any]], removedTile: [String: Any]?, removedIndex: Int?) {
        guard let index = apps.firstIndex(where: isSystemLaunchpadTile) else {
            return (apps, nil, nil)
        }
        var updated = apps
        let removed = updated.remove(at: index)
        return (updated, removed, index)
    }

    static func restoringSystemLaunchpad(
        _ apps: [[String: Any]],
        savedTile: [String: Any]?,
        savedIndex: Int?
    ) -> (apps: [[String: Any]], changed: Bool) {
        if apps.contains(where: isSystemLaunchpadTile) {
            return (apps, false)
        }
        var updated = apps
        let tile = savedTile ?? makeTile(
            appURL: systemLaunchpadURL,
            label: "启动台",
            bundleID: systemLaunchpadBundleID
        )
        let targetIndex = min(max(0, savedIndex ?? 0), updated.count)
        updated.insert(tile, at: targetIndex)
        return (updated, true)
    }
}

// MARK: - Standalone Dock Pseudo-Launchpad Manager

enum DockManagerError: LocalizedError {
    case inspectionModeBlocked
    case helperBinaryMissing
    case helperIconMissing
    case commandFailed(String)
    case plistReadWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .inspectionModeBlocked:
            return "UI 检查模式下不修改系统程序坞。"
        case .helperBinaryMissing:
            return "缺少独立启动台辅助可执行文件（BenchLaunchpadLauncher）。"
        case .helperIconMissing:
            return "缺少启动台图标资源（BenchLaunchpad.icns）。"
        case .commandFailed(let detail):
            return "系统程序坞操作失败：\(detail)"
        case .plistReadWriteFailed(let detail):
            return "无法读写程序坞配置：\(detail)"
        }
    }
}

@MainActor
enum DockLaunchpadManager {
    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"

    static var helperBundleID: String {
        RuntimeConfiguration.isPreview
            ? "com.ben.bench.preview.launchpad-tile"
            : "com.ben.bench.launchpad-tile"
    }

    static var helperAppURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/启动台.app", isDirectory: true)
    }

    static func currentDockState() -> (benchTilePresent: Bool, systemLaunchpadHidden: Bool) {
        guard !RuntimeConfiguration.isUIInspection else { return (false, false) }
        guard let plist = exportDockPlist() else { return (false, false) }
        let apps = plist["persistent-apps"] as? [[String: Any]] ?? []
        let benchPresent = apps.contains { DockPlistTransform.isBenchTile($0, bundleID: helperBundleID) }
        let systemPresent = apps.contains { DockPlistTransform.isSystemLaunchpadTile($0) }
        let systemHidden = DockIntegration.hasSystemLaunchpad && !systemPresent
        return (benchPresent, systemHidden)
    }

    static func setBenchDockTileVisible(_ visible: Bool) -> Result<String, DockManagerError> {
        guard !RuntimeConfiguration.isUIInspection else { return .failure(.inspectionModeBlocked) }
        do {
            try backupDockOnceIfNeeded()
            var plist = try exportDockPlistOrThrow()
            let apps = plist["persistent-apps"] as? [[String: Any]] ?? []

            if visible {
                try createOrUpdateHelperBundle()
                let tile = DockPlistTransform.makeTile(
                    appURL: helperAppURL,
                    label: "启动台",
                    bundleID: helperBundleID
                )
                let fallback = Defaults.systemLaunchpadSavedIndex ?? 0
                let result = DockPlistTransform.addingBenchTile(
                    apps,
                    tile: tile,
                    bundleID: helperBundleID,
                    fallbackIndex: fallback
                )
                if result.changed {
                    plist["persistent-apps"] = result.apps
                    try importDockPlistAndRestart(plist)
                }
                return .success("已在程序坞添加启动台图标。")
            } else {
                let result = DockPlistTransform.removingBenchTile(apps, bundleID: helperBundleID)
                if result.changed {
                    plist["persistent-apps"] = result.apps
                    try importDockPlistAndRestart(plist)
                }
                try? FileManager.default.removeItem(at: helperAppURL)
                return .success("已从程序坞移除 Bench 启动台图标。")
            }
        } catch let error as DockManagerError {
            return .failure(error)
        } catch {
            return .failure(.plistReadWriteFailed(error.localizedDescription))
        }
    }

    static func setSystemLaunchpadHidden(_ hidden: Bool) -> Result<String, DockManagerError> {
        guard !RuntimeConfiguration.isUIInspection else { return .failure(.inspectionModeBlocked) }
        do {
            try backupDockOnceIfNeeded()
            var plist = try exportDockPlistOrThrow()
            let apps = plist["persistent-apps"] as? [[String: Any]] ?? []

            if hidden {
                let result = DockPlistTransform.hidingSystemLaunchpad(apps)
                if let removed = result.removedTile, let idx = result.removedIndex {
                    saveSystemTile(removed)
                    Defaults.systemLaunchpadSavedIndex = idx
                    plist["persistent-apps"] = result.apps
                    try importDockPlistAndRestart(plist)
                }
                return .success("已隐藏系统自带启动台。")
            } else {
                let savedTile = loadSystemTile()
                let result = DockPlistTransform.restoringSystemLaunchpad(
                    apps,
                    savedTile: savedTile,
                    savedIndex: Defaults.systemLaunchpadSavedIndex
                )
                if result.changed {
                    plist["persistent-apps"] = result.apps
                    try importDockPlistAndRestart(plist)
                }
                return .success("已恢复系统自带启动台。")
            }
        } catch let error as DockManagerError {
            return .failure(error)
        } catch {
            return .failure(.plistReadWriteFailed(error.localizedDescription))
        }
    }

    // MARK: - Private helpers

    private static func createOrUpdateHelperBundle() throws {
        let launcherSrc = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/BenchLaunchpadLauncher")
        guard FileManager.default.isExecutableFile(atPath: launcherSrc.path) else {
            throw DockManagerError.helperBinaryMissing
        }
        guard let iconSrc = Bundle.main.url(forResource: DockIntegration.launchpadDockIconName, withExtension: "icns") else {
            throw DockManagerError.helperIconMissing
        }

        let fm = FileManager.default
        let appURL = helperAppURL
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macos = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)

        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        let exeDst = macos.appendingPathComponent("BenchLaunchpadLauncher")
        if fm.fileExists(atPath: exeDst.path) { try fm.removeItem(at: exeDst) }
        try fm.copyItem(at: launcherSrc, to: exeDst)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exeDst.path)

        let iconDst = resources.appendingPathComponent("BenchLaunchpad.icns")
        if fm.fileExists(atPath: iconDst.path) { try fm.removeItem(at: iconDst) }
        try fm.copyItem(at: iconSrc, to: iconDst)

        let info: [String: Any] = [
            "CFBundleDevelopmentRegion": "zh_CN",
            "CFBundleDisplayName": "启动台",
            "CFBundleName": "启动台",
            "CFBundleExecutable": "BenchLaunchpadLauncher",
            "CFBundleIconFile": "BenchLaunchpad",
            "CFBundleIdentifier": helperBundleID,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "15.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "BenchTargetURL": "\(RuntimeConfiguration.urlScheme)://launchpad"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"), options: [.atomic])
        try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"), options: [.atomic])

        try runProcess("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", appURL.path])
        if fm.isExecutableFile(atPath: lsregisterPath) {
            _ = try? runProcess(lsregisterPath, ["-f", appURL.path])
        }
    }

    private static func exportDockPlist() -> [String: Any]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["export", "com.apple.dock", "-"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        } catch {
            return nil
        }
    }

    private static func exportDockPlistOrThrow() throws -> [String: Any] {
        guard let plist = exportDockPlist() else {
            throw DockManagerError.plistReadWriteFailed("defaults export com.apple.dock 失败")
        }
        return plist
    }

    private static func backupDockOnceIfNeeded() throws {
        let backupURL = BenchPaths.file("dock-backup.plist")
        guard !FileManager.default.fileExists(atPath: backupURL.path) else { return }
        let plist = try exportDockPlistOrThrow()
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: backupURL, options: [.atomic])
    }

    private static func importDockPlistAndRestart(_ plist: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bench-dock-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp, options: [.atomic])
        try runProcess("/usr/bin/defaults", ["import", "com.apple.dock", tmp.path])
        try runProcess("/usr/bin/killall", ["Dock"])
    }

    private static func saveSystemTile(_ tile: [String: Any]) {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: tile, format: .xml, options: 0) else { return }
        try? data.write(to: BenchPaths.file("system-launchpad-tile.plist"), options: [.atomic])
    }

    private static func loadSystemTile() -> [String: Any]? {
        guard let data = try? Data(contentsOf: BenchPaths.file("system-launchpad-tile.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    @discardableResult
    private static func runProcess(_ path: String, _ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try proc.run()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw DockManagerError.commandFailed(msg)
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }
}
