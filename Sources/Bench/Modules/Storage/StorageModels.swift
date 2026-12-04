import Foundation
import Darwin
import AppKit

// MARK: - Disk & Swap Telemetry

struct DiskSwapSnapshot: Equatable, Sendable {
    let totalBytes: UInt64
    let availableBytes: UInt64
    let swapTotalBytes: UInt64
    let swapUsedBytes: UInt64
    let capturedAt: Date

    var usedBytes: UInt64 {
        totalBytes >= availableBytes ? totalBytes - availableBytes : 0
    }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }

    var availableGB: Double {
        Double(availableBytes) / 1_073_741_824.0
    }

    var swapUsedGB: Double {
        Double(swapUsedBytes) / 1_073_741_824.0
    }

    func isLowDisk(thresholdGB: Int) -> Bool {
        guard totalBytes > 0, thresholdGB > 0 else { return false }
        return availableBytes < UInt64(thresholdGB) * 1_073_741_824
    }

    func isHighSwap(thresholdGB: Int) -> Bool {
        guard thresholdGB > 0 else { return false }
        return swapUsedBytes >= UInt64(thresholdGB) * 1_073_741_824
    }

    static let empty = DiskSwapSnapshot(
        totalBytes: 0,
        availableBytes: 0,
        swapTotalBytes: 0,
        swapUsedBytes: 0,
        capturedAt: .distantPast
    )

    static func live(now: Date = Date()) -> DiskSwapSnapshot {
        let root = URL(fileURLWithPath: "/")
        let values = try? root.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        let total = UInt64(max(0, values?.volumeTotalCapacity ?? 0))
        let available: UInt64
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = UInt64(important)
        } else {
            available = UInt64(max(0, values?.volumeAvailableCapacity ?? 0))
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0

        return DiskSwapSnapshot(
            totalBytes: total,
            availableBytes: available,
            swapTotalBytes: swapOK ? swap.xsu_total : 0,
            swapUsedBytes: swapOK ? swap.xsu_used : 0,
            capturedAt: now
        )
    }
}

// MARK: - Cleanable Items

enum StorageCleanCategory: String, CaseIterable, Codable, Sendable {
    case systemInstaller
    case duplicateInstallers
    case projectBuilds
    case tempLibraries
    case appCaches

    var title: String {
        switch self {
        case .systemInstaller: return "系统安装器残留"
        case .duplicateInstallers: return "历史安装包与更新残留"
        case .projectBuilds: return "项目构建产物"
        case .tempLibraries: return "临时运行库冗余"
        case .appCaches: return "大体积应用缓存"
        }
    }

    var isReviewOnly: Bool {
        self == .appCaches
    }

    var symbol: String {
        switch self {
        case .systemInstaller: return "opticaldisc"
        case .duplicateInstallers: return "shippingbox"
        case .projectBuilds: return "hammer"
        case .tempLibraries: return "tray.full"
        case .appCaches: return "internaldrive"
        }
    }
}

struct StorageCleanItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String
    let category: StorageCleanCategory
    let paths: [URL]
    let sizeBytes: UInt64
    let defaultSelected: Bool

    var isReviewOnly: Bool { category.isReviewOnly }
    var primaryPath: URL? { paths.first }
}

// MARK: - Silent Update Blocker

enum UpdateMechanism: Equatable, Sendable {
    case microsoftMAU
    case googleKeystone
    case sparkle(domain: String)

    var badge: String {
        switch self {
        case .microsoftMAU: return "MAU"
        case .googleKeystone: return "Keystone"
        case .sparkle: return "Sparkle"
        }
    }
}

struct UpdateBlockTarget: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleID: String
    let mechanism: UpdateMechanism
    let appPath: String?
    var isBlocked: Bool
    let note: String
}

// MARK: - Byte Formatting

enum StorageFormat {
    static func bytes(_ count: UInt64) -> String {
        if count == 0 { return "0 MB" }
        let gb = Double(count) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(count) / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.0f MB", mb)
        }
        let kb = max(1, Double(count) / 1024.0)
        return String(format: "%.0f KB", kb)
    }
}

// MARK: - Top Memory / Swap Processes

struct SwapProcessEntry: Identifiable, Equatable, Sendable {
    let pid: pid_t
    let name: String
    let bundleIdentifier: String?
    let bundlePath: String?
    let memoryBytes: UInt64
    let processCount: Int

    var id: pid_t { pid }
}

enum SwapProcessInspector {
    /// Collects the top `limit` user-facing running apps sorted by total physical+compressed
    /// memory footprint (`ri_phys_footprint`, aggregating helper processes belonging to the same `.app` bundle).
    /// Requires zero special permissions.
    @MainActor
    static func topUserApps(limit: Int = 5) -> [SwapProcessEntry] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let regularApps = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular &&
            app.processIdentifier != myPID &&
            !app.isTerminated &&
            app.bundleIdentifier != "com.apple.finder"
        }
        guard !regularApps.isEmpty else { return [] }

        // Map canonical .app bundle prefix -> main NSRunningApplication
        var appByBundlePath: [String: NSRunningApplication] = [:]
        for app in regularApps {
            if let path = app.bundleURL?.standardizedFileURL.path {
                appByBundlePath[path] = app
            }
        }
        let sortedBundlePrefixes = appByBundlePath.keys.sorted { $0.count > $1.count }

        // Gather all PIDs and sum ri_phys_footprint into owning .app (or direct pid)
        var bytesByPID: [pid_t: UInt64] = [:]
        var countByPID: [pid_t: Int] = [:]
        let regularPIDSet = Set(regularApps.map(\.processIdentifier))

        let estimated = proc_listallpids(nil, 0)
        let capacity = max(Int(estimated) + 64, 512)
        var pids = [pid_t](repeating: 0, count: capacity)
        let filled = pids.withUnsafeMutableBufferPointer { buf -> Int32 in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.stride))
        }
        let pidCount = max(0, Int(filled))

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for i in 0..<pidCount {
            let pid = pids[i]
            guard pid > 0, pid != myPID else { continue }
            guard let footprint = physicalFootprint(for: pid), footprint > 0 else { continue }

            if regularPIDSet.contains(pid) {
                bytesByPID[pid, default: 0] += footprint
                countByPID[pid, default: 0] += 1
                continue
            }

            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard pathLen > 0 else { continue }
            let procPath = String(cString: pathBuffer)
            for prefix in sortedBundlePrefixes {
                if procPath.hasPrefix(prefix + "/") {
                    if let owner = appByBundlePath[prefix] {
                        bytesByPID[owner.processIdentifier, default: 0] += footprint
                        countByPID[owner.processIdentifier, default: 0] += 1
                    }
                    break
                }
            }
        }

        var entries: [SwapProcessEntry] = []
        for app in regularApps {
            let pid = app.processIdentifier
            let total = bytesByPID[pid] ?? physicalFootprint(for: pid) ?? 0
            guard total > 0 else { continue }
            entries.append(SwapProcessEntry(
                pid: pid,
                name: app.localizedName ?? app.bundleIdentifier ?? "App (\(pid))",
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL?.path,
                memoryBytes: total,
                processCount: max(1, countByPID[pid] ?? 1)
            ))
        }

        entries.sort { $0.memoryBytes > $1.memoryBytes }
        return Array(entries.prefix(limit))
    }

    private static func physicalFootprint(for pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard result == 0 else { return nil }
        return info.ri_phys_footprint
    }
}
