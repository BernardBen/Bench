import Foundation

struct StorageScanEnvironment: Sendable {
    let applicationsDir: URL
    let macOSInstallDataDir: URL
    let downloadsDir: URL
    let cachesDir: URL
    let appSupportDir: URL
    let derivedDataDir: URL
    let projectRoots: [URL]

    static func live(projectRoots: [String]) -> StorageScanEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return StorageScanEnvironment(
            applicationsDir: URL(fileURLWithPath: "/Applications", isDirectory: true),
            macOSInstallDataDir: URL(fileURLWithPath: "/macOS Install Data", isDirectory: true),
            downloadsDir: home.appendingPathComponent("Downloads", isDirectory: true),
            cachesDir: home.appendingPathComponent("Library/Caches", isDirectory: true),
            appSupportDir: home.appendingPathComponent("Library/Application Support", isDirectory: true),
            derivedDataDir: home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true),
            projectRoots: projectRoots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
    }
}

struct StorageCleanOutcome: Equatable, Sendable {
    let freedBytes: UInt64
    let cleanedCount: Int
    let failures: [String]
}

enum StorageScanner {
    static let minimumUpdateResidueBytes: UInt64 = 50 * 1_048_576      // 50 MB
    static let minimumTempLibraryBytes: UInt64 = 50 * 1_048_576        // 50 MB
    static let minimumBuildArtifactBytes: UInt64 = 100 * 1_048_576     // 100 MB
    static let minimumReviewCacheBytes: UInt64 = 300 * 1_048_576       // 300 MB

    /// Dev package caches and sensitive system caches intentionally excluded from
    /// cleanup suggestions (dev caches immediately rebuild; media analysis spikes CPU).
    private static let excludedCachePrefixes: [String] = [
        "Homebrew",
        "pip",
        "uv",
        "npm",
        "pnpm",
        "yarn",
        "ms-playwright",
        "electron",
        "com.apple.mediaanalysisd",
        "com.apple.helpd",
        "com.apple.bird",
        "CloudKit",
        "GeoServices",
        "JNA"
    ]

    static func scan(environment: StorageScanEnvironment) -> [StorageCleanItem] {
        let fm = FileManager.default
        var results: [StorageCleanItem] = []

        results.append(contentsOf: scanSystemInstallers(env: environment, fm: fm))
        results.append(contentsOf: scanDuplicateInstallers(in: environment.downloadsDir, fm: fm))
        results.append(contentsOf: scanAppUpdateResidues(env: environment, fm: fm))
        results.append(contentsOf: scanTempLibraries(env: environment, fm: fm))
        results.append(contentsOf: scanProjectBuildArtifacts(env: environment, fm: fm))
        results.append(contentsOf: scanReviewAppCaches(env: environment, fm: fm))

        return results.sorted { lhs, rhs in
            if lhs.isReviewOnly != rhs.isReviewOnly {
                return !lhs.isReviewOnly
            }
            return lhs.sizeBytes > rhs.sizeBytes
        }
    }

    static func clean(items: [StorageCleanItem], fileManager: FileManager = .default) -> StorageCleanOutcome {
        var freed: UInt64 = 0
        var cleaned = 0
        var failures: [String] = []

        for item in items {
            var itemFailed = false
            for url in item.paths {
                guard fileManager.fileExists(atPath: url.path) else { continue }
                do {
                    try fileManager.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    do {
                        try fileManager.removeItem(at: url)
                    } catch {
                        itemFailed = true
                        failures.append("\(item.title): \(error.localizedDescription)")
                    }
                }
            }
            if !itemFailed {
                freed += item.sizeBytes
                cleaned += 1
            }
        }
        return StorageCleanOutcome(freedBytes: freed, cleanedCount: cleaned, failures: failures)
    }

    // MARK: - 1. System Installers

    private static func scanSystemInstallers(env: StorageScanEnvironment, fm: FileManager) -> [StorageCleanItem] {
        var items: [StorageCleanItem] = []

        if let entries = try? fm.contentsOfDirectory(
            at: env.applicationsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries {
                let name = entry.lastPathComponent
                guard name.hasPrefix("Install macOS"), name.hasSuffix(".app") else { continue }
                let size = directorySize(at: entry, fm: fm)
                guard size > 0 else { continue }
                items.append(StorageCleanItem(
                    id: "sys-installer:\(entry.path)",
                    title: "\(name.replacingOccurrences(of: ".app", with: "")) 安装器",
                    detail: "系统升级完成后的大型安装镜像残留，确认无需制作启动盘即可安全清理。",
                    category: .systemInstaller,
                    paths: [entry],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        if fm.fileExists(atPath: env.macOSInstallDataDir.path) {
            let size = directorySize(at: env.macOSInstallDataDir, fm: fm)
            if size > 0 {
                items.append(StorageCleanItem(
                    id: "sys-install-data:\(env.macOSInstallDataDir.path)",
                    title: "旧 macOS 安装数据",
                    detail: "位于 /macOS Install Data 的历史升级残留，核实无待完成系统更新后可清理。",
                    category: .systemInstaller,
                    paths: [env.macOSInstallDataDir],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        return items
    }

    // MARK: - 2. Duplicate History Installers in Downloads

    static func scanDuplicateInstallers(in downloadsDir: URL, fm: FileManager = .default) -> [StorageCleanItem] {
        guard let entries = try? fm.contentsOfDirectory(
            at: downloadsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
        struct Candidate {
            let url: URL
            let stem: String
            let size: UInt64
            let modified: Date
        }

        var grouped: [String: [Candidate]] = [:]
        for url in entries {
            let ext = url.pathExtension.lowercased()
            guard installerExtensions.contains(ext) else { continue }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else { continue }
            let size = UInt64(max(0, vals.fileSize ?? 0))
            guard size > 0 else { continue }
            let stem = normalizedInstallerStem(from: url.deletingPathExtension().lastPathComponent)
            guard !stem.isEmpty else { continue }
            let mod = vals.contentModificationDate ?? .distantPast
            grouped[stem.lowercased(), default: []].append(Candidate(url: url, stem: stem, size: size, modified: mod))
        }

        var items: [StorageCleanItem] = []
        for (key, group) in grouped where group.count >= 2 {
            let sorted = group.sorted { $0.modified > $1.modified }
            let older = Array(sorted.dropFirst())
            let totalSize = older.reduce(UInt64(0)) { $0 + $1.size }
            guard totalSize > 0 else { continue }
            let displayStem = sorted[0].stem
            items.append(StorageCleanItem(
                id: "dup-installer:\(key)",
                title: "\(displayStem) 历史安装包（\(older.count) 个旧版本）",
                detail: "检测到 \(group.count) 个历史版本安装包，自动保留最新 1 份，仅清理其余 \(older.count) 份旧包。",
                category: .duplicateInstallers,
                paths: older.map(\.url),
                sizeBytes: totalSize,
                defaultSelected: true
            ))
        }
        return items
    }

    /// Normalizes version numbers, architecture suffixes and duplicate markers like "(1)"
    /// so `UU远程-3.2.1.dmg`, `UU远程_3.4.0_arm64 (1).dmg` group cleanly under `UU远程`.
    static func normalizedInstallerStem(from rawName: String) -> String {
        var name = rawName
        // Strip trailing " (1)", " (2)" duplicate suffixes
        name = name.replacingOccurrences(of: #"\s*\(\d+\)\s*$"#, with: "", options: .regularExpression)
        // Strip version / arch / build tails: -v1.2.3, _3.4.5, -arm64, -universal, -macos, -darwin
        name = name.replacingOccurrences(
            of: #"[\s._-]*(v?\d+(?:\.\d+)+.*|arm64|x86_64|x64|universal|macos|osx|darwin|setup|installer|mac|release).*$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        name = name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_.")))
        return name
    }

    // MARK: - 3. App Update Staging / ShipIt Residues

    private static func scanAppUpdateResidues(env: StorageScanEnvironment, fm: FileManager) -> [StorageCleanItem] {
        var items: [StorageCleanItem] = []

        // Known update staging directories (e.g. Feishu/Lark update unpack directory)
        let knownTargets: [(id: String, title: String, url: URL, detail: String)] = [
            (
                "update-lark-shell",
                "飞书更新下载与解包残留",
                env.appSupportDir.appendingPathComponent("LarkShell/update", isDirectory: true),
                "飞书自动更新留下的安装包与解包缓存，确认当前飞书未在更新后可清理。"
            ),
            (
                "update-mau-cache",
                "Microsoft AutoUpdate 下载缓存",
                env.cachesDir.appendingPathComponent("com.microsoft.autoupdate2", isDirectory: true),
                "微软 Edge / Office 自动更新下载的临时缓存。"
            )
        ]

        for target in knownTargets where fm.fileExists(atPath: target.url.path) {
            let size = directorySize(at: target.url, fm: fm)
            guard size >= minimumUpdateResidueBytes else { continue }
            items.append(StorageCleanItem(
                id: target.id,
                title: target.title,
                detail: target.detail,
                category: .duplicateInstallers,
                paths: [target.url],
                sizeBytes: size,
                defaultSelected: true
            ))
        }

        // Squirrel / ShipIt update caches (*.ShipIt in ~/Library/Caches)
        if let cacheEntries = try? fm.contentsOfDirectory(
            at: env.cachesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in cacheEntries where entry.lastPathComponent.hasSuffix(".ShipIt") {
                let size = directorySize(at: entry, fm: fm)
                guard size >= minimumUpdateResidueBytes else { continue }
                let appHint = entry.lastPathComponent.replacingOccurrences(of: ".ShipIt", with: "")
                items.append(StorageCleanItem(
                    id: "shipit:\(entry.path)",
                    title: "\(appHint) 自动更新残留",
                    detail: "Electron / Squirrel 后台下载的更新暂存包，清理不影响已安装版本。",
                    category: .duplicateInstallers,
                    paths: [entry],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        return items
    }

    // MARK: - 4. Temp Libraries (e.g. JNA temp)

    private static func scanTempLibraries(env: StorageScanEnvironment, fm: FileManager) -> [StorageCleanItem] {
        var items: [StorageCleanItem] = []
        let jnaTemp = env.cachesDir.appendingPathComponent("JNA/temp", isDirectory: true)
        if fm.fileExists(atPath: jnaTemp.path) {
            let size = directorySize(at: jnaTemp, fm: fm)
            if size >= minimumTempLibraryBytes {
                items.append(StorageCleanItem(
                    id: "jna-temp:\(jnaTemp.path)",
                    title: "JNA 临时运行库",
                    detail: "Java / 播放器等应用积累的历史临时动态库，退出相关进程后可安全清理。",
                    category: .tempLibraries,
                    paths: [jnaTemp],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }
        return items
    }

    // MARK: - 5. Project Build Artifacts (User-configured roots + Xcode DerivedData)

    static func scanProjectBuildArtifacts(env: StorageScanEnvironment, fm: FileManager = .default) -> [StorageCleanItem] {
        var items: [StorageCleanItem] = []

        if fm.fileExists(atPath: env.derivedDataDir.path) {
            let size = directorySize(at: env.derivedDataDir, fm: fm)
            if size >= minimumBuildArtifactBytes {
                items.append(StorageCleanItem(
                    id: "xcode-derived:\(env.derivedDataDir.path)",
                    title: "Xcode DerivedData 构建产物",
                    detail: "仅清理编译索引与中间产物，保留全部源码；下次打开 Xcode 会自动重建。",
                    category: .projectBuilds,
                    paths: [env.derivedDataDir],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        var visitedBuildDirs = Set<String>()
        for root in env.projectRoots {
            guard fm.fileExists(atPath: root.path) else { continue }
            findBuildDirectories(in: root, depth: 0, maxDepth: 4, fm: fm, visited: &visitedBuildDirs, results: &items)
        }

        return items
    }

    private static func findBuildDirectories(
        in dir: URL,
        depth: Int,
        maxDepth: Int,
        fm: FileManager,
        visited: inout Set<String>,
        results: inout [StorageCleanItem]
    ) {
        guard depth <= maxDepth else { return }

        // Check Rust `target/` next to `Cargo.toml`
        let cargoToml = dir.appendingPathComponent("Cargo.toml")
        let rustTarget = dir.appendingPathComponent("target", isDirectory: true)
        if fm.fileExists(atPath: cargoToml.path),
           fm.fileExists(atPath: rustTarget.path),
           visited.insert(rustTarget.standardizedFileURL.path).inserted {
            let size = directorySize(at: rustTarget, fm: fm)
            if size >= minimumBuildArtifactBytes {
                results.append(StorageCleanItem(
                    id: "rust-target:\(rustTarget.path)",
                    title: "\(dir.lastPathComponent) · Rust target 构建目录",
                    detail: "仅清理编译产物，保留全部源码；停止构建任务后可安全清理。",
                    category: .projectBuilds,
                    paths: [rustTarget],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        // Check Swift `.build/` next to `Package.swift`
        let packageSwift = dir.appendingPathComponent("Package.swift")
        let swiftBuild = dir.appendingPathComponent(".build", isDirectory: true)
        if fm.fileExists(atPath: packageSwift.path),
           fm.fileExists(atPath: swiftBuild.path),
           visited.insert(swiftBuild.standardizedFileURL.path).inserted {
            let size = directorySize(at: swiftBuild, fm: fm)
            if size >= minimumBuildArtifactBytes {
                results.append(StorageCleanItem(
                    id: "swift-build:\(swiftBuild.path)",
                    title: "\(dir.lastPathComponent) · Swift .build 构建目录",
                    detail: "仅清理 SwiftPM 编译缓存，保留全部源码。",
                    category: .projectBuilds,
                    paths: [swiftBuild],
                    sizeBytes: size,
                    defaultSelected: true
                ))
            }
        }

        guard depth < maxDepth,
              let children = try? fm.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else { return }

        let skipDirs: Set<String> = ["target", ".build", "node_modules", ".git", "Pods", "DerivedData", "artifacts"]
        for child in children {
            let name = child.lastPathComponent
            if skipDirs.contains(name) || name.hasSuffix(".app") || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") {
                continue
            }
            guard let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isDirectory == true, vals.isSymbolicLink != true else { continue }
            findBuildDirectories(in: child, depth: depth + 1, maxDepth: maxDepth, fm: fm, visited: &visited, results: &results)
        }
    }

    // MARK: - 6. Review-Only Large App Caches (Deduplicated, Dev Caches Excluded)

    private static func scanReviewAppCaches(env: StorageScanEnvironment, fm: FileManager) -> [StorageCleanItem] {
        guard let entries = try? fm.contentsOfDirectory(
            at: env.cachesDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var items: [StorageCleanItem] = []
        for entry in entries {
            let name = entry.lastPathComponent
            // Never touch Apple system/media caches (com.apple.* triggers TCC prompts
            // such as Apple Music / Media Library and Photos).
            if name.lowercased().hasPrefix("com.apple.") { continue }
            if name.hasSuffix(".ShipIt") || name == "com.microsoft.autoupdate2" { continue }
            if excludedCachePrefixes.contains(where: { name.localizedCaseInsensitiveContains($0) }) { continue }
            guard let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isDirectory == true, vals.isSymbolicLink != true else { continue }
            let size = directorySize(at: entry, fm: fm)
            guard size >= minimumReviewCacheBytes else { continue }
            items.append(StorageCleanItem(
                id: "app-cache:\(entry.path)",
                title: "\(name) 应用缓存",
                detail: "单应用大体积缓存，建议先退出对应软件再清理；默认不自动勾选。",
                category: .appCaches,
                paths: [entry],
                sizeBytes: size,
                defaultSelected: false
            ))
        }
        return Array(items.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(10))
    }

    // MARK: - Helpers

    static func directorySize(at url: URL, fm: FileManager = .default) -> UInt64 {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return UInt64(max(0, vals?.totalFileAllocatedSize ?? vals?.fileSize ?? 0))
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey, .isSymbolicLinkKey],
            options: []
        ) else { return 0 }

        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true,
                  vals.isRegularFile == true else { continue }
            total += UInt64(max(0, vals.totalFileAllocatedSize ?? vals.fileSize ?? 0))
        }
        return total
    }
}
