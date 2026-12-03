import Foundation
import SwiftUI
import AppKit

@MainActor
final class StorageModule: BaseModule {
    static let lowFreeThresholdPresetsGB = [10, 15, 20, 30, 50, 80]
    static let highSwapThresholdPresetsGB = [4, 6, 8, 12, 16, 24]

    private let permitsRuntime: Bool
    private let telemetryProvider: @Sendable () -> DiskSwapSnapshot
    private let scanner: @Sendable ([String]) -> [StorageCleanItem]
    private let cleaner: @Sendable ([StorageCleanItem]) -> StorageCleanOutcome
    private let updateBackend: any UpdatePreferenceBackend
    private let discoverUpdaters: @Sendable (any UpdatePreferenceBackend) -> [UpdateBlockTarget]
    private let notificationsAllowed: () -> Bool
    private let sendNotification: (String, String, String) -> Void
    private let now: () -> Date

    @Published private(set) var snapshot: DiskSwapSnapshot = .empty
    @Published private(set) var cleanItems: [StorageCleanItem] = []
    @Published var selectedCleanIDs: Set<String> = []
    @Published private(set) var isScanning = false
    @Published private(set) var isCleaning = false
    @Published private(set) var lastScannedAt: Date?
    @Published private(set) var updateTargets: [UpdateBlockTarget] = []

    @Published var alertEnabled: Bool {
        didSet {
            guard oldValue != alertEnabled else { return }
            Defaults.storageAlertEnabled = alertEnabled
            if alertEnabled {
                if permitsRuntime {
                    installObservers()
                    refreshTelemetry()
                }
            } else {
                tearDownObservers()
            }
        }
    }

    @Published var lowFreeThresholdGB: Int {
        didSet {
            guard oldValue != lowFreeThresholdGB else { return }
            Defaults.storageLowFreeThresholdGB = lowFreeThresholdGB
            evaluateAlerts()
        }
    }

    @Published var highSwapThresholdGB: Int {
        didSet {
            guard oldValue != highSwapThresholdGB else { return }
            Defaults.storageHighSwapThresholdGB = highSwapThresholdGB
            evaluateAlerts()
        }
    }

    @Published var projectRoots: [String] {
        didSet {
            guard oldValue != projectRoots else { return }
            Defaults.storageProjectRoots = projectRoots
        }
    }

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var scanTask: Task<Void, Never>?
    private var cleanTask: Task<Void, Never>?
    private var lastAlertAt: [String: Date] = [:]

    var selectedCleanItems: [StorageCleanItem] {
        cleanItems.filter { selectedCleanIDs.contains($0.id) }
    }

    var selectedCleanTotalBytes: UInt64 {
        selectedCleanItems.reduce(UInt64(0)) { $0 + $1.sizeBytes }
    }

    var priorityItems: [StorageCleanItem] {
        cleanItems.filter { !$0.isReviewOnly }
    }

    var reviewItems: [StorageCleanItem] {
        cleanItems.filter { $0.isReviewOnly }
    }

    convenience init(defaultEnabled: Bool = true) {
        self.init(
            defaultEnabled: defaultEnabled,
            permitsRuntime: !RuntimeConfiguration.isUIInspection,
            telemetryProvider: { DiskSwapSnapshot.live() },
            scanner: { roots in
                StorageScanner.scan(environment: .live(projectRoots: roots))
            },
            cleaner: { items in
                StorageScanner.clean(items: items)
            },
            updateBackend: LiveUpdatePreferenceBackend(),
            discoverUpdaters: { backend in
                UpdateBlockerService.discoverTargets(backend: backend)
            },
            notificationsAllowed: { PermissionCenter.shared.state(for: .notifications) == .granted },
            sendNotification: { title, body, id in
                BenchNotify.send(title: title, body: body, id: id)
            },
            now: Date.init
        )
    }

    init(
        defaultEnabled: Bool,
        permitsRuntime: Bool,
        telemetryProvider: @escaping @Sendable () -> DiskSwapSnapshot,
        scanner: @escaping @Sendable ([String]) -> [StorageCleanItem],
        cleaner: @escaping @Sendable ([StorageCleanItem]) -> StorageCleanOutcome,
        updateBackend: any UpdatePreferenceBackend,
        discoverUpdaters: @escaping @Sendable (any UpdatePreferenceBackend) -> [UpdateBlockTarget],
        notificationsAllowed: @escaping () -> Bool,
        sendNotification: @escaping (String, String, String) -> Void,
        now: @escaping () -> Date = Date.init
    ) {
        self.permitsRuntime = permitsRuntime
        self.telemetryProvider = telemetryProvider
        self.scanner = scanner
        self.cleaner = cleaner
        self.updateBackend = updateBackend
        self.discoverUpdaters = discoverUpdaters
        self.notificationsAllowed = notificationsAllowed
        self.sendNotification = sendNotification
        self.now = now
        self.alertEnabled = Defaults.storageAlertEnabled
        let savedFree = Defaults.storageLowFreeThresholdGB
        self.lowFreeThresholdGB = Self.lowFreeThresholdPresetsGB.contains(savedFree) ? savedFree : 15
        let savedSwap = Defaults.storageHighSwapThresholdGB
        self.highSwapThresholdGB = Self.highSwapThresholdPresetsGB.contains(savedSwap) ? savedSwap : 8
        self.projectRoots = Defaults.storageProjectRoots
        super.init(id: .storage, defaultEnabled: defaultEnabled)
    }

    /// Isolated test constructor with zero UserDefaults/timer side effects.
    init(
        initiallyEnabled: Bool,
        lowFreeThresholdGB: Int = 15,
        highSwapThresholdGB: Int = 8,
        telemetryProvider: @escaping @Sendable () -> DiskSwapSnapshot,
        scanner: @escaping @Sendable ([String]) -> [StorageCleanItem] = { _ in [] },
        cleaner: @escaping @Sendable ([StorageCleanItem]) -> StorageCleanOutcome = { _ in
            StorageCleanOutcome(freedBytes: 0, cleanedCount: 0, failures: [])
        },
        updateBackend: any UpdatePreferenceBackend = LiveUpdatePreferenceBackend(),
        discoverUpdaters: @escaping @Sendable (any UpdatePreferenceBackend) -> [UpdateBlockTarget] = { _ in [] },
        notificationsAllowed: @escaping () -> Bool = { false },
        sendNotification: @escaping (String, String, String) -> Void = { _, _, _ in },
        now: @escaping () -> Date = Date.init
    ) {
        self.permitsRuntime = true
        self.telemetryProvider = telemetryProvider
        self.scanner = scanner
        self.cleaner = cleaner
        self.updateBackend = updateBackend
        self.discoverUpdaters = discoverUpdaters
        self.notificationsAllowed = notificationsAllowed
        self.sendNotification = sendNotification
        self.now = now
        self.alertEnabled = true
        self.lowFreeThresholdGB = lowFreeThresholdGB
        self.highSwapThresholdGB = highSwapThresholdGB
        self.projectRoots = []
        super.init(id: .storage, initiallyEnabled: initiallyEnabled, onEnabledChange: { _ in })
    }

    override var requiredPermissions: [PermissionKind] { [] }

    override func start() {
        guard permitsRuntime else { return }
        if alertEnabled {
            installObservers()
        }
        refreshTelemetry()
    }

    override func stop() {
        scanTask?.cancel()
        scanTask = nil
        cleanTask?.cancel()
        cleanTask = nil
        tearDownObservers()
        isScanning = false
        isCleaning = false
        setStatus("已暂停")
    }

    private func tearDownObservers() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    override func refresh() {
        refreshTelemetry()
        refreshUpdateTargets()
    }

    func refreshTelemetry() {
        guard permitsRuntime else { return }
        snapshot = telemetryProvider()
        updateStatusText()
        evaluateAlerts()
    }

    func scanCleanableItems() {
        guard permitsRuntime, !isScanning, !isCleaning else { return }
        isScanning = true
        let roots = projectRoots
        let activeScanner = scanner
        scanTask?.cancel()
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let found = activeScanner(roots)
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.cleanItems = found
                self.selectedCleanIDs = Set(found.filter(\.defaultSelected).map(\.id))
                self.lastScannedAt = self.now()
                self.isScanning = false
                self.refreshTelemetry()
            }
        }
    }

    func toggleCleanSelection(_ id: String) {
        if selectedCleanIDs.contains(id) {
            selectedCleanIDs.remove(id)
        } else {
            selectedCleanIDs.insert(id)
        }
    }

    func cleanSelectedItems() {
        guard permitsRuntime, !isCleaning, !selectedCleanItems.isEmpty else { return }
        let itemsToClean = selectedCleanItems
        let activeCleaner = cleaner
        isCleaning = true
        cleanTask?.cancel()
        cleanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = activeCleaner(itemsToClean)
            await MainActor.run {
                guard let self else { return }
                self.isCleaning = false
                if outcome.cleanedCount > 0 {
                    let message = "已释放 \(StorageFormat.bytes(outcome.freedBytes))（\(outcome.cleanedCount) 项已移至废纸篓）"
                    NotificationCenter.default.post(
                        name: .benchToast,
                        object: ToastMessage(text: message, icon: "checkmark.circle.fill")
                    )
                }
                if !outcome.failures.isEmpty {
                    NotificationCenter.default.post(
                        name: .benchToast,
                        object: ToastMessage(text: "部分项目未能清理，可能需要管理员权限", icon: "exclamationmark.triangle.fill")
                    )
                }
                self.scanCleanableItems()
            }
        }
    }

    func addProjectRoot(_ path: String) {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !projectRoots.contains(normalized) else { return }
        projectRoots.append(normalized)
        scanCleanableItems()
    }

    func removeProjectRoot(_ path: String) {
        projectRoots.removeAll { $0 == path }
        scanCleanableItems()
    }

    func refreshUpdateTargets() {
        guard permitsRuntime else { return }
        let backend = updateBackend
        let discover = discoverUpdaters
        Task.detached(priority: .utility) { [weak self] in
            let targets = discover(backend)
            await MainActor.run {
                self?.updateTargets = targets
            }
        }
    }

    func setUpdateBlocked(_ blocked: Bool, for targetID: String) {
        guard let index = updateTargets.firstIndex(where: { $0.id == targetID }) else { return }
        let target = updateTargets[index]
        UpdateBlockerService.setBlocked(blocked, mechanism: target.mechanism, backend: updateBackend)
        updateTargets[index].isBlocked = UpdateBlockerService.isBlocked(mechanism: target.mechanism, backend: updateBackend)
        let statusMsg = updateTargets[index].isBlocked
            ? "已禁止 \(target.name) 后台静默更新"
            : "已恢复 \(target.name) 正常更新"
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: statusMsg, icon: updateTargets[index].isBlocked ? "hand.raised.fill" : "arrow.triangle.2.circlepath")
        )
    }

    private func updateStatusText() {
        guard isEnabled else {
            setStatus("已暂停")
            return
        }
        guard snapshot.totalBytes > 0 else {
            setStatus("运行中")
            return
        }
        setStatus("可用 \(StorageFormat.bytes(snapshot.availableBytes))")
    }

    private func installObservers() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshTelemetry()
                }
            }
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshTelemetry()
                }
            }
        }
    }

    func evaluateAlerts() {
        guard alertEnabled, notificationsAllowed() else { return }
        let current = now()
        let quietWindow: TimeInterval = 6 * 60 * 60

        if snapshot.isLowDisk(thresholdGB: lowFreeThresholdGB) {
            if lastAlertAt["low-disk"].map({ current.timeIntervalSince($0) >= quietWindow }) ?? true {
                lastAlertAt["low-disk"] = current
                sendNotification(
                    "磁盘可用空间不足",
                    "当前仅剩 \(StorageFormat.bytes(snapshot.availableBytes))（低于 \(lowFreeThresholdGB) GB 预警线），建议及时清理避免系统卡顿或崩溃。",
                    "storage-low-disk"
                )
            }
        } else if snapshot.availableGB >= Double(lowFreeThresholdGB) + 5 {
            lastAlertAt.removeValue(forKey: "low-disk")
        }

        if snapshot.isHighSwap(thresholdGB: highSwapThresholdGB) {
            if lastAlertAt["high-swap"].map({ current.timeIntervalSince($0) >= quietWindow }) ?? true {
                lastAlertAt["high-swap"] = current
                sendNotification(
                    "Swap 内存交换占用偏高",
                    "当前 Swap 已占用 \(StorageFormat.bytes(snapshot.swapUsedBytes))（超过 \(highSwapThresholdGB) GB 预警线），建议关闭部分高内存应用或重启释放空间。",
                    "storage-high-swap"
                )
            }
        } else if snapshot.swapUsedGB < max(1, Double(highSwapThresholdGB) - 2) {
            lastAlertAt.removeValue(forKey: "high-swap")
        }
    }
}
