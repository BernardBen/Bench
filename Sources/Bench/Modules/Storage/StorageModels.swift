import Foundation
import Darwin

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
