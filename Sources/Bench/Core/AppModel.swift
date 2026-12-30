import Foundation
import SwiftUI
import Combine
import AppKit

enum Destination: Hashable {
    case module(ModuleID)
    case settings
    case permissions
    case shortcuts
}

@MainActor
final class AppModel: ObservableObject {
    let permissions = PermissionCenter.shared
    let shortcuts = ShortcutCenter.shared

    let clipboard: ClipboardModule
    let capture: CaptureModule
    let mouse: MouseModule
    let windowTiling: WindowTilingModule
    let battery: BatteryModule
    let storage: StorageModule
    let launchpad: LaunchpadController

    @Published private(set) var navigation = WorkbenchNavigation()
    var settingsSection: SettingsSection { navigation.section }
    @Published var toasts: [ToastMessage] = []
    @Published var showOnboarding: Bool = false
    @Published var mainWindowVisible: Bool = false

    private var cancellables = Set<AnyCancellable>()
    private var hasStarted = false

    var allModules: [any BenchModule] {
        let available: [ModuleID: any BenchModule] = [
            .clipboard: clipboard,
            .capture: capture,
            .mouse: mouse,
            .windowTiling: windowTiling,
            .battery: battery,
            .storage: storage
        ]
        return ActiveFeaturePolicy.moduleIDs.compactMap { available[$0] }
    }

    init() {
        clipboard = ClipboardModule()
        capture = CaptureModule()
        mouse = MouseModule()
        windowTiling = WindowTilingModule()
        battery = BatteryModule()
        storage = StorageModule()
        launchpad = LaunchpadController()

        shortcuts.externalCombosProvider = { [weak windowTiling] in
            guard let hotKeys = windowTiling?.hotKeys else { return [] }
            return WindowTilingShortcutKind.allCases.map { ($0.title, hotKeys.combo(for: $0)) }
        }
        shortcuts.start()
        observe()
        windowTiling.onOpenPermissions = { [weak self] in self?.open(.permissions) }
        windowTiling.onOpenShortcuts = { [weak self] in self?.selectSettingsSection(.shortcuts) }
        capture.onDidWriteCanonicalImageToPasteboard = { [weak clipboard] in
            clipboard?.monitor.poll()
        }
        clipboard.panel.onPinImageToDesktop = { [weak capture] image, scale in
            capture?.pinImage(image, scale: scale)
        }

        showOnboarding = !Defaults.hasCompletedOnboarding
    }

    func module(_ id: ModuleID) -> (any BenchModule)? {
        allModules.first { $0.id == id }
    }

    func activate() {
        guard !hasStarted else { return }
        hasStarted = true
        for module in allModules where module.isEnabled {
            module.start()
        }
        if !storage.isEnabled {
            storage.start()
        }
        permissions.refresh()
    }

    func exportDiagnostics() -> URL {
        let payload: [String: Any] = [
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "accessibility": permissions.state(for: .accessibility) == .granted,
            "mouseEnabled": mouse.isEnabled,
            "mouseTapInstalled": mouse.tapInstalled,
            "windowTilingEnabled": windowTiling.isEnabled,
            "batteryEnabled": battery.isEnabled,
            "batteryDeviceCount": battery.devices.count,
            "storageAlertEnabled": storage.alertEnabled,
            "storageAvailableBytes": storage.snapshot.availableBytes,
            "storageSwapUsedBytes": storage.snapshot.swapUsedBytes,
            "clipboardItems": clipboard.store.items.count
        ]
        let url = BenchPaths.file("diagnostics.json")
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    func shutdown() {
        PermissionSettingsGuideController.shared.stop()
        clipboard.hidePanel()
        launchpad.shutdown()
        clipboard.store.saveNow()
        for module in allModules { module.stop() }
    }

    // MARK: Navigation

    func open(_ destination: Destination) {
        navigation.open(destination)
        NotificationCenter.default.post(name: .benchShowMain, object: nil)
    }

    func openModule(_ id: ModuleID) { open(.module(id)) }

    func selectSettingsSection(_ section: SettingsSection) {
        navigation.select(section)
    }

    func returnToSettings() { navigation.returnToSettings() }

    func toggleMainWindow() {
        NotificationCenter.default.post(name: .benchToggleMain, object: nil)
    }

    func toggleClipboard() {
        clipboard.togglePanel()
    }

    func startRegionCapture() {
        capture.startRegionCapture()
    }

    func toggleSmoothScrolling() {
        mouse.toggleSmooth()
    }

    func toggleLaunchpad() {
        launchpad.toggle()
    }

    // MARK: Observation

    private func observe() {
        // Only a complete OS check can start/reconcile an enabled mouse service.
        // Never equate navigation to System Settings with a successful grant.
        permissions.$snapshot.sink { [weak self] checked in
            guard !checked.isChecking, checked.lastCheckedAt != nil else { return }
            self?.mouse.permissionsDidRefresh(checked.states, retryUnavailable: checked.retryUnavailableServices)
            self?.windowTiling.permissionsDidRefresh(checked.states)
        }.store(in: &cancellables)

        for module in allModules {
            guard let base = module as? BaseModule else { continue }
            base.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }

        NotificationCenter.default.publisher(for: .benchToast)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self, let toast = note.object as? ToastMessage else { return }
                self.toasts.append(toast)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_400_000_000)
                    self.toasts.removeAll { $0.id == toast.id }
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: ShortcutCenter.didTrigger)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self, let action = note.object as? ShortcutAction else { return }
                switch action {
                case .summon: self.toggleMainWindow()
                case .clipboard: self.toggleClipboard()
                case .captureRegion: self.startRegionCapture()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .benchToggleClipboard)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.toggleClipboard() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .benchToggleSmooth)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.toggleSmoothScrolling() }
            .store(in: &cancellables)

    }
}
