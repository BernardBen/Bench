import Foundation
import SwiftUI
import AppKit

@MainActor
final class MouseModule: BaseModule {
    let tap = MouseEventTap()

    private let actionPersistence: MouseActionPersistence

    @Published var buttonActions: [String: String] {
        didSet { actionPersistence.saveButtons(buttonActions) }
    }
    @Published var gestureActions: [String: String] {
        didSet { actionPersistence.saveGestures(gestureActions) }
    }
    @Published var disabledApps: [String] {
        didSet {
            Defaults.mouseDisabledApps = disabledApps
            tap.cancelSmoothScroll()
        }
    }
    @Published private(set) var conflicts: [String] = []
    @Published private(set) var tapInstalled = false

    private let permitsRuntime: Bool
    private var runtimeSession = MouseRuntimeSession()
    private var checkedPermissions = MouseRuntimePermissions()
    private var conflictTimer: Timer?
    private var wakeObservers: [NSObjectProtocol] = []

    override init(id: ModuleID = .mouse, defaultEnabled: Bool = false) {
        self.permitsRuntime = !RuntimeConfiguration.isUIInspection
        let persistence = MouseActionPersistence.live
        self.actionPersistence = persistence
        self.buttonActions = persistence.loadButtons()
        self.gestureActions = persistence.loadGestures()
        self.disabledApps = Defaults.mouseDisabledApps
        super.init(id: id, defaultEnabled: defaultEnabled)
        tap.module = self
    }

    /// Isolated mapping-editor initialization: no live preferences or runtime
    /// startup. Tests edit mappings only; enabling still requires explicit intent.
    init(actionPersistence: MouseActionPersistence) {
        self.permitsRuntime = false
        self.actionPersistence = actionPersistence
        self.buttonActions = actionPersistence.loadButtons()
        self.gestureActions = actionPersistence.loadGestures()
        self.disabledApps = []
        super.init(id: .mouse, initiallyEnabled: false, onEnabledChange: { _ in })
        tap.module = self
    }

    override var requiredPermissions: [PermissionKind] { [.accessibility] }

    override func start() {
        guard permitsRuntime, isEnabled, !runtimeSession.isActive else { return }
        let generation = runtimeSession.start()
        MouseSensitivityController.live.reapplySavedPreset()
        reconcileTap()
        guard runtimeSession.accepts(generation) else { return }
        installWakeObservers(generation: generation)
        checkConflicts()
        guard runtimeSession.accepts(generation) else { return }
        conflictTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.runtimeSession.accepts(generation) else { return }
                self.checkConflicts()
                // Self-heal if macOS quietly invalidated the event tap after sleep/idle.
                if !self.tap.isInstalled {
                    self.reconcileTap()
                }
            }
        }
    }

    override func stop() {
        runtimeSession.stop() // shutdown can leave the persisted module switch on
        removeWakeObservers()
        tap.stop()
        tapInstalled = false
        conflictTimer?.invalidate(); conflictTimer = nil
        setStatus("已暂停")
    }

    private func installWakeObservers(generation: UInt64) {
        removeWakeObservers()
        let wsCenter = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in names {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.recoverAfterWake(generation: generation)
                }
            }
            wakeObservers.append(token)
        }
    }

    private func removeWakeObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in wakeObservers {
            wsCenter.removeObserver(token)
        }
        wakeObservers.removeAll()
    }

    private func recoverAfterWake(generation: UInt64) {
        guard runtimeSession.accepts(generation), isEnabled else { return }
        // Force-recreate the CGEventTap because WindowServer can drop mach ports across sleep/wake.
        tap.stop()
        reconcileTap()
        MouseSensitivityController.live.reapplySavedPreset()
        // USB wireless receivers often finish re-enumerating 1-2s after wake; re-apply once more.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.runtimeSession.accepts(generation), self.isEnabled else { return }
            if !self.tap.isInstalled {
                self.reconcileTap()
            }
            MouseSensitivityController.live.reapplySavedPreset()
        }
    }

    /// AppModel forwards actual completed checks, never speculative request results.
    func permissionsDidRefresh(_ states: [PermissionKind: PermissionState], retryUnavailable: Bool = false) {
        let running = permitsRuntime && isEnabled && runtimeSession.isActive
        var retry = Set<MouseRuntimePermissions.Change>()
        if running && retryUnavailable && !tap.isInstalled {
            retry.insert(.tap)
        }
        let changes = checkedPermissions.update(states, running: running, retry: retry)
        if changes.contains(.tap) { reconcileTap() }
    }

    private func reconcileTap() {
        let permission = checkedPermissions[.accessibility]
        if permission == .granted && AXIsProcessTrusted() {
            tap.start()
            tapInstalled = tap.isInstalled
            setStatus(tapInstalled ? "运行中" : "未生效，请检查辅助功能权限后重试")
        } else {
            tap.stop()
            tapInstalled = false
            setStatus(permission == nil || permission == .unknown ? "正在检查辅助功能权限" : "需要辅助功能权限")
        }
        NotificationCenter.default.post(name: .benchMouseStatusChanged, object: nil)
    }

    func checkConflicts() {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        conflicts = MouseToolConflicts.names(for: running)
    }

    func setSmoothEnabled(_ enabled: Bool) {
        if !enabled { tap.cancelSmoothScroll() }
        Defaults.mouseSmoothEnabled = enabled
        NotificationCenter.default.post(name: .benchMouseStatusChanged, object: nil)
    }

    func toggleSmooth() {
        if !isEnabled { isEnabled = true }
        setSmoothEnabled(!Defaults.mouseSmoothEnabled)
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(
                text: Defaults.mouseSmoothEnabled ? "平滑滚动已开启" : "平滑滚动已关闭",
                icon: "wind",
                tint: BenchTheme.mouse
            )
        )
    }

    func action(for button: MouseButtonID) -> MouseAction {
        MouseActionResolver.action(for: button, in: buttonActions)
    }

    func setAction(_ action: MouseAction, for button: MouseButtonID) {
        buttonActions[button.rawValue] = action.rawValue
    }

    func action(for direction: MouseGestureDirection) -> MouseAction {
        MouseActionResolver.action(for: direction, in: gestureActions)
    }

    func setAction(_ action: MouseAction, for direction: MouseGestureDirection) {
        gestureActions[direction.rawValue] = action.rawValue
    }

    func actionBinding(for button: MouseButtonID) -> Binding<String> {
        Binding(
            get: { self.action(for: button).rawValue },
            set: { self.setAction(MouseAction(rawValue: $0) ?? .none, for: button) }
        )
    }

    func actionBinding(for direction: MouseGestureDirection) -> Binding<String> {
        Binding(
            get: { self.action(for: direction).rawValue },
            set: { self.setAction(MouseAction(rawValue: $0) ?? .none, for: direction) }
        )
    }

    func chooseAppException() -> String? {
        switch ApplicationPicker.pick() {
        case .success(nil):
            return nil
        case .success(let selection?):
            let updated = ApplicationSelection.adding(selection, to: disabledApps)
            guard updated != disabledApps else { return "\(selection.name) 已在列表中。" }
            disabledApps = updated
            return "已添加 \(selection.name)。"
        case .failure(let error):
            return error.localizedDescription
        }
    }

    func removeException(_ bundle: String) {
        disabledApps.removeAll { $0 == bundle }
    }

    func resetDefaults() {
        tap.cancelSmoothScroll()
        Defaults.mouseSmoothEnabled = true
        Defaults.mouseInvertVertical = false
        Defaults.mouseInvertHorizontal = false
        Defaults.mouseIncludeTrackpad = false
        Defaults.mouseBypassModifiers = true
        Defaults.mouseSmoothStep = 1.0
        Defaults.mouseSmoothDuration = 0.20
        Defaults.mouseHorizontalSensitivity = 1.0
        buttonActions = [:]
        gestureActions = [:]
        disabledApps = []
        Defaults.mouseGestureButton = 3
        NotificationCenter.default.post(name: .benchMouseStatusChanged, object: nil)
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: "鼠标设置已恢复默认", icon: "arrow.counterclockwise", tint: BenchTheme.mouse)
        )
    }
}
