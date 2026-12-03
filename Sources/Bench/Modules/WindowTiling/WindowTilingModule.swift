import Foundation
import SwiftUI
import AppKit
import ApplicationServices

@MainActor
final class WindowTilingModule: BaseModule {
    let hotKeys: WindowTilingHotKeys
    let controller = WindowTilingController()
    private let hud = WindowTilingHUD()
    private lazy var splitPicker = WindowSplitPickerController()

    var onOpenPermissions: (() -> Void)?
    var onOpenShortcuts: (() -> Void)?

    @Published var gap: WindowTilingGap {
        didSet {
            guard oldValue != gap else { return }
            Defaults.windowTilingGap = gap.rawValue
        }
    }

    @Published private(set) var activePreset: WindowSplitPreset?
    @Published private(set) var activeMembers: [WindowSplitGroupMember<AXWindowKey>] = []
    @Published private(set) var restorableCount: Int = 0
    @Published private(set) var lastOutcomeText: String?

    var canRestoreSplit: Bool { restorableCount > 0 }

    private let permitsRuntime: Bool

    init(defaultEnabled: Bool = true) {
        self.permitsRuntime = !RuntimeConfiguration.isUIInspection
        self.gap = WindowTilingGap(rawValue: Defaults.windowTilingGap) ?? .none
        self.hotKeys = WindowTilingHotKeys(dependencies: .live)
        super.init(id: .windowTiling, defaultEnabled: defaultEnabled)

        self.hotKeys.onTrigger = { [weak self] kind in
            switch kind {
            case .splitPicker:
                self?.toggleSplitPicker()
            case .restoreSplit:
                self?.restoreLastSplit()
            }
        }

        self.controller.configureAutoReflowContext(
            gapProvider: { [weak self] in self?.gap ?? .none }
        )
        self.controller.onAutomaticReflow = { [weak self] outcome in
            guard let self else { return }
            self.syncControllerState()
            self.handleReflowOutcome(outcome, isAutomatic: true)
        }
    }

    override var requiredPermissions: [PermissionKind] { [.accessibility] }

    override func start() {
        guard permitsRuntime, isEnabled else { return }
        hotKeys.setActive(true)
        updateStatus(accessibilityGranted: AXIsProcessTrusted())
    }

    override func stop() {
        splitPicker.hide()
        hud.hide()
        controller.stopWatching()
        hotKeys.setActive(false)
        setStatus("已暂停")
    }

    func permissionsDidRefresh(_ states: [PermissionKind: PermissionState]) {
        guard permitsRuntime, isEnabled else { return }
        updateStatus(accessibilityGranted: states[.accessibility] == .granted && AXIsProcessTrusted())
    }

    private func updateStatus(accessibilityGranted: Bool) {
        setStatus(accessibilityGranted ? "运行中" : "待授权辅助功能")
    }

    func openSplitPicker(preset: WindowSplitPreset? = nil) {
        guard permitsRuntime, isEnabled else { return }
        splitPicker.show(
            initialPreset: preset,
            shortcutDisplay: hotKeys.pickerCombo.display,
            restoreShortcutDisplay: hotKeys.restoreCombo.display,
            activePreset: activePreset,
            activeMembers: activeMembers,
            canRestore: canRestoreSplit,
            enumerate: { [weak self] in self?.controller.enumerateOpenWindows() ?? [] },
            onApply: { [weak self] chosenPreset, selections, screen in
                self?.applySplit(preset: chosenPreset, selections: selections, targetScreen: screen)
            },
            onRestoreAll: { [weak self] in
                self?.restoreLastSplit()
            },
            onRemoveActiveMember: { [weak self] memberID in
                self?.removeFromActiveSplit(memberID)
            },
            onOpenPermissions: { [weak self] in
                self?.onOpenPermissions?()
            }
        )
    }

    func toggleSplitPicker(preset: WindowSplitPreset? = nil) {
        guard permitsRuntime, isEnabled else { return }
        splitPicker.toggle(
            initialPreset: preset,
            shortcutDisplay: hotKeys.pickerCombo.display,
            restoreShortcutDisplay: hotKeys.restoreCombo.display,
            activePreset: activePreset,
            activeMembers: activeMembers,
            canRestore: canRestoreSplit,
            enumerate: { [weak self] in self?.controller.enumerateOpenWindows() ?? [] },
            onApply: { [weak self] chosenPreset, selections, screen in
                self?.applySplit(preset: chosenPreset, selections: selections, targetScreen: screen)
            },
            onRestoreAll: { [weak self] in
                self?.restoreLastSplit()
            },
            onRemoveActiveMember: { [weak self] memberID in
                self?.removeFromActiveSplit(memberID)
            },
            onOpenPermissions: { [weak self] in
                self?.onOpenPermissions?()
            }
        )
    }

    func restoreLastSplit() {
        guard permitsRuntime, isEnabled else { return }
        let outcome = controller.restoreLastSplit()
        syncControllerState()
        switch outcome {
        case .restored(let appNames):
            let joined = appNames.joined(separator: " + ")
            lastOutcomeText = "已还原上次分屏：\(joined)"
            hud.show(message: "已还原 · \(joined)", icon: "arrow.uturn.backward", duration: 1.3)

        case .needsAccessibility:
            notifyAccessibilityMissing()

        case .nothingToRestore:
            let message = "未生效：当前没有可还原的分屏记录"
            lastOutcomeText = message
            hud.show(message: message, icon: "arrow.uturn.backward")

        case .failed:
            let message = "未生效：原分屏窗口已关闭或无法还原"
            lastOutcomeText = message
            hud.show(message: message, icon: "exclamationmark.triangle")
        }
    }

    func removeFromActiveSplit(_ windowID: AXWindowKey) {
        guard permitsRuntime, isEnabled else { return }
        guard let outcome = controller.removeFromActiveSplit(
            windowID,
            gap: gap
        ) else {
            return
        }
        syncControllerState()
        handleReflowOutcome(outcome, isAutomatic: false)
    }

    private func applySplit(
        preset: WindowSplitPreset,
        selections: [WindowTilingController.OpenWindowCandidate?],
        targetScreen: NSScreen?
    ) {
        let outcome = controller.applySplitLayout(
            preset: preset,
            selections: selections,
            gap: gap,
            targetScreen: targetScreen
        )
        syncControllerState()
        handleSplitOutcome(outcome)
    }

    private func syncControllerState() {
        activePreset = controller.activeSplitPreset
        activeMembers = controller.activeSplitMembers
        restorableCount = controller.restorableCount
        splitPicker.syncActiveState(
            preset: activePreset,
            members: activeMembers,
            canRestore: canRestoreSplit
        )
    }

    private func handleSplitOutcome(_ outcome: WindowTilingController.WindowSplitOutcome) {
        switch outcome {
        case .applied(let preset, let appNames):
            let joined = appNames.joined(separator: " + ")
            lastOutcomeText = "已应用「\(preset.title)」：\(joined)"
            hud.show(message: "\(preset.title) · \(joined)", icon: "rectangle.split.2x1", duration: 1.3)

        case .needsAccessibility:
            notifyAccessibilityMissing()

        case .noSelection:
            break

        case .failed:
            let message = "未生效：所选窗口不支持自动调整"
            lastOutcomeText = message
            hud.show(message: message, icon: "exclamationmark.triangle")
        }
    }

    private func handleReflowOutcome(_ outcome: WindowTilingController.WindowSplitReflowOutcome, isAutomatic: Bool) {
        switch outcome {
        case .downgradedToLeftRight(let appNames, _):
            let joined = appNames.joined(separator: " + ")
            lastOutcomeText = "已切换为左右分屏（1:1）：\(joined)"
            hud.show(message: "已切换为左右分屏 · \(joined)", icon: "rectangle.split.2x1", duration: 1.3)

        case .exitedRestored(let appName):
            lastOutcomeText = "已退出分屏并还原：\(appName)"
            hud.show(message: "已还原原位 · \(appName)", icon: "arrow.uturn.backward", duration: 1.2)

        case .exitedEmpty:
            lastOutcomeText = "已退出分屏"
            if !isAutomatic {
                hud.show(message: "已退出分屏", icon: "rectangle.split.2x1", duration: 1.0)
            }
        }
    }

    private func notifyAccessibilityMissing() {
        let message = "未生效：请先开启「辅助功能」权限"
        lastOutcomeText = message
        hud.show(message: message, icon: "hand.raised.fill")
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(
                text: "请先在「系统权限」开启辅助功能，再使用组合分屏与还原",
                icon: "rectangle.split.2x1",
                tint: BenchTheme.windowTiling
            )
        )
    }
}
