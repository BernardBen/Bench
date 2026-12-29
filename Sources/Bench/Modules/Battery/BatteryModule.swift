import Foundation
import SwiftUI
import AppKit
import IOKit.ps

@MainActor
final class BatteryModule: BaseModule {
    static let thresholdPresets = [15, 20, 30]

    private let provider: any BluetoothBatteryProbing
    private let permitsRuntime: Bool
    private let notificationsAllowed: () -> Bool
    private let sendLowBatteryNotification: (BluetoothBatteryDevice, Int) -> Void
    private let now: () -> Date

    @Published private(set) var devices: [BluetoothBatteryDevice] = []
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var isRefreshing = false

    @Published var showInMenuBar: Bool {
        didSet {
            guard oldValue != showInMenuBar else { return }
            Defaults.batteryShowInMenuBar = showInMenuBar
        }
    }

    @Published var lowBatteryAlertEnabled: Bool {
        didSet {
            guard oldValue != lowBatteryAlertEnabled else { return }
            Defaults.batteryLowAlertEnabled = lowBatteryAlertEnabled
            if lowBatteryAlertEnabled {
                evaluateLowBatteryAlerts()
            }
        }
    }

    @Published var lowBatteryThreshold: Int {
        didSet {
            guard oldValue != lowBatteryThreshold else { return }
            Defaults.batteryLowThreshold = lowBatteryThreshold
            evaluateLowBatteryAlerts()
        }
    }

    private var refreshTask: Task<Void, Never>?
    private var fallbackTimer: Timer?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var wakeObserver: NSObjectProtocol?
    private var bluetoothStatusObserver: NSObjectProtocol?
    private var lastNotifiedAt: [String: Date] = [:]
    private var callbackToken: BatteryPowerCallbackBox?

    convenience init(defaultEnabled: Bool = true) {
        self.init(
            provider: LiveBluetoothBatteryProvider(),
            defaultEnabled: defaultEnabled,
            permitsRuntime: !RuntimeConfiguration.isUIInspection,
            notificationsAllowed: { PermissionCenter.shared.state(for: .notifications) == .granted },
            sendLowBatteryNotification: { device, level in
                let safeID = "bt-battery-" + device.id.replacingOccurrences(of: ":", with: "-")
                BenchNotify.send(
                    title: "\(device.name) 电量偏低",
                    body: "剩余 \(level)%，请注意充电或更换电池。",
                    id: safeID
                )
            },
            now: Date.init
        )
    }

    init(
        provider: any BluetoothBatteryProbing,
        defaultEnabled: Bool,
        permitsRuntime: Bool,
        notificationsAllowed: @escaping () -> Bool,
        sendLowBatteryNotification: @escaping (BluetoothBatteryDevice, Int) -> Void,
        now: @escaping () -> Date = Date.init
    ) {
        self.provider = provider
        self.permitsRuntime = permitsRuntime
        self.notificationsAllowed = notificationsAllowed
        self.sendLowBatteryNotification = sendLowBatteryNotification
        self.now = now
        self.showInMenuBar = Defaults.batteryShowInMenuBar
        self.lowBatteryAlertEnabled = Defaults.batteryLowAlertEnabled
        let savedThreshold = Defaults.batteryLowThreshold
        self.lowBatteryThreshold = Self.thresholdPresets.contains(savedThreshold) ? savedThreshold : 20
        super.init(id: .battery, defaultEnabled: defaultEnabled)
    }

    /// Isolated test constructor with explicit enabled state and zero UserDefaults/timer side effects.
    init(
        provider: any BluetoothBatteryProbing,
        initiallyEnabled: Bool,
        threshold: Int = 20,
        notificationsAllowed: @escaping () -> Bool = { false },
        sendLowBatteryNotification: @escaping (BluetoothBatteryDevice, Int) -> Void = { _, _ in },
        now: @escaping () -> Date = Date.init
    ) {
        self.provider = provider
        self.permitsRuntime = true
        self.notificationsAllowed = notificationsAllowed
        self.sendLowBatteryNotification = sendLowBatteryNotification
        self.now = now
        self.showInMenuBar = true
        self.lowBatteryAlertEnabled = true
        self.lowBatteryThreshold = threshold
        super.init(id: .battery, initiallyEnabled: initiallyEnabled, onEnabledChange: { _ in })
    }

    override var requiredPermissions: [PermissionKind] { [] }

    override func start() {
        guard permitsRuntime, isEnabled else { return }
        installObservers()
        refreshNow()
    }

    override func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSourceRunLoopSource = nil
        }
        callbackToken?.invalidate()
        callbackToken = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let bluetoothStatusObserver {
            DistributedNotificationCenter.default().removeObserver(bluetoothStatusObserver)
            self.bluetoothStatusObserver = nil
        }
        isRefreshing = false
        setStatus("已暂停")
    }

    func refreshIfStale(maxAge: TimeInterval = 15) {
        guard permitsRuntime, isEnabled, !isRefreshing else { return }
        if let lastUpdatedAt, now().timeIntervalSince(lastUpdatedAt) < maxAge {
            return
        }
        refreshNow()
    }

    func refreshNow() {
        guard permitsRuntime, !isRefreshing else { return }
        isRefreshing = true
        let activeProvider = provider
        refreshTask = Task { [weak self] in
            let fetched = await activeProvider.fetchDevices()
            guard let self, !Task.isCancelled else { return }
            self.devices = fetched
            self.lastUpdatedAt = self.now()
            self.isRefreshing = false
            self.updateStatusText()
            self.evaluateLowBatteryAlerts()
        }
    }

    func performRefreshNowForTesting() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let fetched = await provider.fetchDevices()
        devices = fetched
        lastUpdatedAt = now()
        isRefreshing = false
        updateStatusText()
        evaluateLowBatteryAlerts()
    }

    private func updateStatusText() {
        guard isEnabled else {
            setStatus("已暂停")
            return
        }
        setStatus(devices.isEmpty ? "监听中" : "已发现 \(devices.count) 台设备")
    }

    private func installObservers() {
        if powerSourceRunLoopSource == nil {
            let box = BatteryPowerCallbackBox { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refreshIfStale(maxAge: 2)
                }
            }
            let ptr = Unmanaged.passUnretained(box).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ ctx in
                guard let ctx else { return }
                let box = Unmanaged<BatteryPowerCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.fire()
            }, ptr)?.takeRetainedValue() {
                callbackToken = box
                powerSourceRunLoopSource = source
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIfStale(maxAge: 0)
                }
            }
        }

        if bluetoothStatusObserver == nil {
            bluetoothStatusObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.bluetooth.status"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIfStale(maxAge: 1)
                }
            }
        }

        if fallbackTimer == nil {
            let timer = Timer(timeInterval: 45, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIfStale(maxAge: 40)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }
    }

    private func evaluateLowBatteryAlerts() {
        guard isEnabled, lowBatteryAlertEnabled, notificationsAllowed() else { return }
        let current = now()
        let quietWindow: TimeInterval = 24 * 60 * 60

        for device in devices {
            guard device.isLowBattery(threshold: lowBatteryThreshold),
                  let level = device.reading.lowestLevel else {
                if let level = device.reading.lowestLevel,
                   level >= lowBatteryThreshold + 10 || device.reading.isCharging {
                    lastNotifiedAt.removeValue(forKey: device.id)
                }
                continue
            }

            if let previous = lastNotifiedAt[device.id],
               current.timeIntervalSince(previous) < quietWindow {
                continue
            }
            lastNotifiedAt[device.id] = current
            sendLowBatteryNotification(device, level)
        }
    }
}

private final class BatteryPowerCallbackBox: @unchecked Sendable {
    private var handler: (() -> Void)?

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    func fire() {
        handler?()
    }

    func invalidate() {
        handler = nil
    }
}
