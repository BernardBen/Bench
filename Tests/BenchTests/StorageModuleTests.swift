import Foundation
import Testing
@testable import Bench

struct StorageModuleTests {
    private final class MemoryUpdateBackend: UpdatePreferenceBackend, @unchecked Sendable {
        var strings: [String: String] = [:]
        var ints: [String: Int] = [:]
        var bools: [String: Bool] = [:]
        var disabledAgents: [String: Bool] = [:]
        var clearedPaths: [String] = []

        private func k(_ domain: String, _ key: String) -> String { "\(domain)::\(key)" }

        func string(forKey key: String, domain: String) -> String? { strings[k(domain, key)] }
        func integer(forKey key: String, domain: String) -> Int? { ints[k(domain, key)] }
        func bool(forKey key: String, domain: String) -> Bool? { bools[k(domain, key)] }

        func setString(_ value: String?, forKey key: String, domain: String) {
            strings[k(domain, key)] = value
        }
        func setInteger(_ value: Int?, forKey key: String, domain: String) {
            ints[k(domain, key)] = value
        }
        func setBool(_ value: Bool?, forKey key: String, domain: String) {
            bools[k(domain, key)] = value
        }
        func setLaunchAgentDisabled(_ disabled: Bool, label: String) {
            disabledAgents[label] = disabled
        }
        func clearCachedUpdaterPayloads(at relativePaths: [String]) {
            clearedPaths.append(contentsOf: relativePaths)
        }
    }

    @Test func diskAndSwapThresholdEvaluationRespectsUserThresholds() {
        let gib: UInt64 = 1_073_741_824
        let snap = DiskSwapSnapshot(
            totalBytes: 256 * gib,
            availableBytes: 18 * gib,
            swapTotalBytes: 12 * gib,
            swapUsedBytes: 10 * gib,
            capturedAt: Date()
        )

        #expect(!snap.isLowDisk(thresholdGB: 15))
        #expect(snap.isLowDisk(thresholdGB: 20))
        #expect(snap.isHighSwap(thresholdGB: 8))
        #expect(!snap.isHighSwap(thresholdGB: 12))
    }

    @Test func duplicateInstallersKeepNewestAndFlagOlderVersions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bench-storage-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let old1 = tempDir.appendingPathComponent("UU远程-3.1.0-arm64.dmg")
        let old2 = tempDir.appendingPathComponent("UU远程-3.2.0-arm64.dmg")
        let newest = tempDir.appendingPathComponent("UU远程-3.4.0-arm64.dmg")
        let single = tempDir.appendingPathComponent("UniqueTool-1.0.dmg")

        let payload = Data(repeating: 0xAB, count: 4096)
        for (idx, file) in [old1, old2, newest, single].enumerated() {
            try payload.write(to: file)
            let mod = Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 3600))
            try FileManager.default.setAttributes([.modificationDate: mod], ofItemAtPath: file.path)
        }

        let items = StorageScanner.scanDuplicateInstallers(in: tempDir)
        #expect(items.count == 1)
        let dup = try #require(items.first)
        let names = Set(dup.paths.map(\.lastPathComponent))
        #expect(dup.paths.count == 2)
        #expect(!names.contains(newest.lastPathComponent))
        #expect(names.contains(old1.lastPathComponent))
        #expect(names.contains(old2.lastPathComponent))
        #expect(dup.sizeBytes == 8192)
    }

    @Test func updateBlockerTogglesAndRestoresMAUKeystoneAndSparkle() {
        let backend = MemoryUpdateBackend()

        // Microsoft MAU + EdgeUpdater
        #expect(!UpdateBlockerService.isBlocked(mechanism: .microsoftMAU, backend: backend))
        UpdateBlockerService.setBlocked(true, mechanism: .microsoftMAU, backend: backend)
        #expect(UpdateBlockerService.isBlocked(mechanism: .microsoftMAU, backend: backend))
        #expect(backend.disabledAgents["com.microsoft.EdgeUpdater.wake"] == true)
        #expect(backend.clearedPaths.contains("Library/Application Support/Microsoft/EdgeUpdater/crx_cache"))
        UpdateBlockerService.setBlocked(false, mechanism: .microsoftMAU, backend: backend)
        #expect(!UpdateBlockerService.isBlocked(mechanism: .microsoftMAU, backend: backend))
        #expect(backend.disabledAgents["com.microsoft.EdgeUpdater.wake"] == false)

        // Google Chrome GoogleUpdater + Keystone
        #expect(!UpdateBlockerService.isBlocked(mechanism: .googleKeystone, backend: backend))
        UpdateBlockerService.setBlocked(true, mechanism: .googleKeystone, backend: backend)
        #expect(UpdateBlockerService.isBlocked(mechanism: .googleKeystone, backend: backend))
        #expect(backend.disabledAgents["com.google.GoogleUpdater.wake"] == true)
        #expect(backend.clearedPaths.contains("Library/Application Support/Google/GoogleUpdater/crx_cache"))
        UpdateBlockerService.setBlocked(false, mechanism: .googleKeystone, backend: backend)
        #expect(!UpdateBlockerService.isBlocked(mechanism: .googleKeystone, backend: backend))
        #expect(backend.disabledAgents["com.google.GoogleUpdater.wake"] == false)

        // Sparkle app
        let sparkle = UpdateMechanism.sparkle(domain: "com.example.App")
        #expect(!UpdateBlockerService.isBlocked(mechanism: sparkle, backend: backend))
        UpdateBlockerService.setBlocked(true, mechanism: sparkle, backend: backend)
        #expect(UpdateBlockerService.isBlocked(mechanism: sparkle, backend: backend))
        #expect(backend.bool(forKey: "SUDownloadUpdates", domain: "com.example.App") == false)
        UpdateBlockerService.setBlocked(false, mechanism: sparkle, backend: backend)
        #expect(!UpdateBlockerService.isBlocked(mechanism: sparkle, backend: backend))
    }

    @MainActor
    @Test func storageModuleSendsThrottledLowDiskAndHighSwapAlerts() {
        let gib: UInt64 = 1_073_741_824
        var currentTime = Date(timeIntervalSince1970: 1_800_000_000)
        var sentIDs: [String] = []

        let module = StorageModule(
            initiallyEnabled: true,
            lowFreeThresholdGB: 20,
            highSwapThresholdGB: 8,
            telemetryProvider: {
                DiskSwapSnapshot(
                    totalBytes: 256 * gib,
                    availableBytes: 12 * gib,
                    swapTotalBytes: 12 * gib,
                    swapUsedBytes: 10 * gib,
                    capturedAt: Date()
                )
            },
            notificationsAllowed: { true },
            sendNotification: { _, _, id in sentIDs.append(id) },
            now: { currentTime }
        )

        module.refreshTelemetry()
        #expect(sentIDs == ["storage-low-disk", "storage-high-swap"])

        // Within 6-hour quiet window -> must not spam
        currentTime = currentTime.addingTimeInterval(3600)
        module.refreshTelemetry()
        #expect(sentIDs.count == 2)

        // Past 6-hour quiet window -> alerts again
        currentTime = currentTime.addingTimeInterval(6 * 3600)
        module.refreshTelemetry()
        #expect(sentIDs.count == 4)

        #expect(!ForegroundReminderPresenter.options(for: "storage-low-disk").isEmpty)
        #expect(!ForegroundReminderPresenter.options(for: "storage-high-swap").isEmpty)
    }
}
