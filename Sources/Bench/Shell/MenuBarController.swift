import AppKit
import SwiftUI
import Combine

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var observer: NSObjectProtocol?
    private var trackingObservers: [NSObjectProtocol] = []
    private var trackedRoot: NSMenu?
    private lazy var launchpadHandoff = LaunchpadMenuActionHandoff(
        cancelTracking: { [weak self] in
            LaunchpadMenuTrace.record("menu.beforeCancel")
            self?.menu.cancelTrackingWithoutAnimation()
            LaunchpadMenuTrace.record("menu.afterCancel")
        },
        open: { [weak self] in self?.model.toggleLaunchpad() })

    private var dpiItem: NSMenuItem?
    private var dpiMenu: NSMenu?
    private var tilingItem: NSMenuItem?
    private var tilingMenu: NSMenu?
    private var clipboardItem: NSMenuItem?
    private var launchpadItem: NSMenuItem?
    private var toolsMenu: NSMenu?
    private var batteryAnchorSeparator: NSMenuItem?
    private var batteryMenuItems: [NSMenuItem] = []
    private var isMenuOpen = false
    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            button.image = BenchStatusIcon.make()
            button.toolTip = "Bench 工作台"
        }

        buildMenu()
        statusItem.menu = menu
        menu.delegate = self
        statusItem.isVisible = Defaults.menuBarIcon
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification,
                     NSMenu.willSendActionNotification, NSMenu.didSendActionNotification] {
            trackingObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated { self?.observeMenuTracking(note) }
            })
        }

        observer = NotificationCenter.default.addObserver(
            forName: .benchMenuBarVisibilityChanged,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let visible = note.object as? Bool ?? true
            Task { @MainActor in self?.statusItem.isVisible = visible }
        }

        model.battery.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isMenuOpen else { return }
                self.rebuildBatteryMenuSection()
            }
            .store(in: &cancellables)
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for observer in trackingObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func observeMenuTracking(_ note: Notification) {
        guard let source = note.object as? NSMenu else { return }
        var ownRoot = menu
        while let parent = ownRoot.supermenu { ownRoot = parent }
        let belongs = source === menu || source === ownRoot
        LaunchpadMenuTrace.record("menu.notification", fields: [
            "name": note.name.rawValue, "object": String(describing: ObjectIdentifier(source)),
            "class": String(describing: type(of: source)), "belongsToStatusMenu": String(belongs)])
        if note.name == NSMenu.didBeginTrackingNotification, belongs {
            trackedRoot = source
            launchpadHandoff.menuDidBeginTracking()
        } else if note.name == NSMenu.didEndTrackingNotification, source === trackedRoot {
            trackedRoot = nil
            launchpadHandoff.menuDidEndTracking()
        }
        // Unknown roots are evidence, not permission to release another menu's
        // request. If this status menu emits no paired notifications, close +
        // the default-mode scheduler still provides the mode boundary.
    }

    private func buildMenu() {
        menu.autoenablesItems = false

        let clipboard = NSMenuItem(title: "剪贴板历史", action: #selector(openClipboard), keyEquivalent: "")
        clipboard.target = self
        clipboard.image = symbol("doc.on.clipboard")
        menu.addItem(clipboard)
        clipboardItem = clipboard

        let launchpad = NSMenuItem(title: "启动台", action: #selector(openLaunchpad), keyEquivalent: "")
        launchpad.target = self
        launchpad.image = symbol("square.grid.3x3")
        menu.addItem(launchpad)
        launchpadItem = launchpad

        menu.addItem(NSMenuItem.separator())

        let speedMenu = NSMenu(title: "鼠标灵敏度")
        for preset in MouseSpeedPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectMouseSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            speedMenu.addItem(item)
        }
        dpiMenu = speedMenu
        let speedItem = NSMenuItem(title: "鼠标灵敏度", action: nil, keyEquivalent: "")
        speedItem.image = symbol("computermouse")
        speedItem.submenu = speedMenu
        menu.addItem(speedItem)
        dpiItem = speedItem

        let tileMenu = NSMenu(title: "窗口分屏")
        tileMenu.autoenablesItems = false
        tilingMenu = tileMenu
        let tileItem = NSMenuItem(title: "窗口分屏", action: nil, keyEquivalent: "")
        tileItem.image = symbol("rectangle.split.2x1")
        tileItem.submenu = tileMenu
        menu.addItem(tileItem)
        tilingItem = tileItem

        let sep = NSMenuItem.separator()
        menu.addItem(sep)
        batteryAnchorSeparator = sep

        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        settings.image = symbol("gearshape")
        menu.addItem(settings)

        menu.addItem(NSMenuItem.separator())

        let quit = NSMenuItem(title: "退出 Bench", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = true
        LaunchpadMenuTrace.record("menu.willOpen")
        launchpadHandoff.menuWillOpen()
        let currentPreset = MouseSensitivityController.live.currentPreset()
        dpiItem?.title = "鼠标灵敏度（\(currentPreset.shortTitle)）"
        dpiMenu?.items.forEach { item in
            guard let raw = item.representedObject as? String,
                  let preset = MouseSpeedPreset(rawValue: raw) else { return }
            item.state = preset == currentPreset ? .on : .off
        }
        tilingItem?.isHidden = !model.windowTiling.isEnabled
        if model.windowTiling.isEnabled {
            refreshWindowTilingMenuItems()
        }
        clipboardItem?.isHidden = !model.clipboard.isEnabled
        clipboardItem?.title = "剪贴板历史（\(model.clipboard.store.items.count)）"
        launchpadItem?.isHidden = !model.launchpad.enabled
        toolsMenu?.items.forEach { item in
            guard let raw = item.representedObject as? String, let id = ModuleID(rawValue: raw) else { return }
            item.state = (model.module(id)?.isEnabled ?? false) ? .on : .off
        }
        if model.battery.isEnabled && model.battery.showInMenuBar {
            model.battery.refreshIfStale(maxAge: 15)
        }
        rebuildBatteryMenuSection()
    }

    private func refreshWindowTilingMenuItems() {
        guard let tilingMenu else { return }
        tilingMenu.removeAllItems()

        let pickerItem = NSMenuItem(title: "组合分屏（选择窗口）…", action: #selector(openSplitPickerMenu), keyEquivalent: "")
        pickerItem.target = self
        pickerItem.attributedTitle = formattedShortcutTitle(
            title: "组合分屏（选择窗口）…",
            shortcut: model.windowTiling.hotKeys.pickerCombo.display
        )
        tilingMenu.addItem(pickerItem)

        let activeMembers = model.windowTiling.activeMembers
        if activeMembers.count == 3 {
            tilingMenu.addItem(NSMenuItem.separator())
            for member in activeMembers {
                let item = NSMenuItem(
                    title: "移出「\(member.appName)」并转为左右分屏",
                    action: #selector(removeActiveSplitMember(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = member.id
                tilingMenu.addItem(item)
            }
        }

        tilingMenu.addItem(NSMenuItem.separator())

        let count = model.windowTiling.restorableCount
        let restoreTitle = count > 1 ? "还原上次分屏（\(count) 个窗口）" : "还原上次分屏"
        let restoreItem = NSMenuItem(title: restoreTitle, action: #selector(restoreLastSplitMenu), keyEquivalent: "")
        restoreItem.target = self
        restoreItem.isEnabled = model.windowTiling.canRestoreSplit
        restoreItem.attributedTitle = formattedShortcutTitle(
            title: restoreTitle,
            shortcut: model.windowTiling.hotKeys.restoreCombo.display,
            enabled: model.windowTiling.canRestoreSplit
        )
        tilingMenu.addItem(restoreItem)
    }

    private func formattedShortcutTitle(title: String, shortcut: String, enabled: Bool = true) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: enabled ? NSColor.labelColor : NSColor.disabledControlTextColor
            ]
        )
        result.append(NSAttributedString(
            string: "   \(shortcut)",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                .foregroundColor: enabled ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor
            ]
        ))
        return result
    }

    private func rebuildBatteryMenuSection() {
        for item in batteryMenuItems {
            menu.removeItem(item)
        }
        batteryMenuItems.removeAll()

        guard model.battery.isEnabled,
              model.battery.showInMenuBar,
              let anchor = batteryAnchorSeparator else { return }
        let anchorIndex = menu.index(of: anchor)
        guard anchorIndex >= 0 else { return }

        var inserted: [NSMenuItem] = []
        let devices = model.battery.devices
        if devices.isEmpty {
            let emptyItem = NSMenuItem(
                title: model.battery.isRefreshing ? "正在读取蓝牙电量…" : "无可用蓝牙设备电量",
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            emptyItem.image = symbol("battery.75")
            inserted.append(emptyItem)
        } else {
            let threshold = model.battery.lowBatteryThreshold
            for device in devices {
                let item = NSMenuItem(title: device.name, action: #selector(openBatterySettings), keyEquivalent: "")
                item.target = self
                item.image = symbol(device.kind.symbol(hasEarbudParts: device.reading.hasEarbudParts))
                item.attributedTitle = formattedBatteryTitle(for: device, lowThreshold: threshold)
                inserted.append(item)
            }
        }
        inserted.append(NSMenuItem.separator())

        for (offset, item) in inserted.enumerated() {
            menu.insertItem(item, at: anchorIndex + 1 + offset)
            batteryMenuItems.append(item)
        }
    }

    private func formattedBatteryTitle(for device: BluetoothBatteryDevice, lowThreshold: Int) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: device.name,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: NSColor.labelColor
            ]
        )
        let label = device.reading.compactMenuLabel
        if !label.isEmpty {
            let levelColor: NSColor
            if device.isLowBattery(threshold: lowThreshold) {
                levelColor = NSColor.systemRed
            } else if device.reading.isCharging {
                levelColor = NSColor.systemGreen
            } else {
                levelColor = NSColor.secondaryLabelColor
            }
            result.append(NSAttributedString(
                string: "  \(label)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
                    .foregroundColor: levelColor
                ]
            ))
        }
        return result
    }

    @objc private func openBench() {
        NotificationCenter.default.post(name: .benchShowMain, object: nil)
    }

    @objc private func openClipboard() {
        model.toggleClipboard()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = false
        LaunchpadMenuTrace.record("menu.didClose")
        launchpadHandoff.menuDidClose()
    }

    @objc private func openLaunchpad() {
        LaunchpadMenuTrace.record("menu.action")
        model.launchpad.captureMenuForeground()
        launchpadHandoff.request()
    }

    @objc private func selectMouseSpeed(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = MouseSpeedPreset(rawValue: raw) else { return }
        MouseSensitivityController.live.apply(preset)
    }

    @objc private func openSplitPickerMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.model.windowTiling.openSplitPicker()
        }
    }

    @objc private func removeActiveSplitMember(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? AXWindowKey else { return }
        DispatchQueue.main.async { [weak self] in
            self?.model.windowTiling.removeFromActiveSplit(id)
        }
    }

    @objc private func restoreLastSplitMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.model.windowTiling.restoreLastSplit()
        }
    }

    @objc private func openSettings() {
        launchpadHandoff.request { [weak self] in self?.model.open(.settings) }
    }

    @objc private func openBatterySettings() {
        launchpadHandoff.request { [weak self] in self?.model.openModule(.battery) }
    }

    /// Opt-in own-menu inspection only: no global event injection or AX access.
    func performLaunchpadMenuInspection(didDispatch: @escaping @MainActor (Bool) -> Void) {
        guard PreviewLaunchpadMenuInspection.isRequested else { didDispatch(false); return }
        inspectMenuItem(#selector(openLaunchpad), didDispatch: didDispatch)
    }

    func performSettingsMenuInspection(didDispatch: @escaping @MainActor (Bool) -> Void) {
        guard PreviewSettingsFocusInspection.isRequested else { didDispatch(false); return }
        inspectMenuItem(#selector(openSettings), didDispatch: didDispatch)
    }

    private func inspectMenuItem(_ action: Selector, didDispatch: @escaping @MainActor (Bool) -> Void) {
        // Leave the inspection Task before entering AppKit's menu tracking loop.
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.statusItem.button else { didDispatch(false); return }
            let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] timer in
                MainActor.assumeIsolated {
                    // The same timer is registered in two modes; dispatch exactly once.
                    timer.invalidate()
                    guard let self else { didDispatch(false); return }
                    var ownRoot = self.menu
                    while let parent = ownRoot.supermenu { ownRoot = parent }
                    guard let tracked = self.trackedRoot,
                          tracked === self.menu || tracked === ownRoot,
                          let index = self.menu.items.firstIndex(where: { $0.action == action && $0.target === self }) else {
                        LaunchpadMenuTrace.record("inspection.menuNoDispatch", fields: ["reason": "own-menu-not-tracking"])
                        didDispatch(false)
                        return
                    }
                    LaunchpadMenuTrace.record("inspection.menuTimer", fields: ["ownMenuTracking": "true"])
                    // A synchronous didSendAction from this exact menu acknowledges
                    // the selected action, rather than treating performClick as success.
                    var acknowledged = false
                    let observer = NotificationCenter.default.addObserver(
                        forName: NSMenu.didSendActionNotification, object: self.menu, queue: .main
                    ) { _ in MainActor.assumeIsolated { acknowledged = true } }
                    self.menu.performActionForItem(at: index)
                    NotificationCenter.default.removeObserver(observer)
                    self.menu.cancelTrackingWithoutAnimation()
                    LaunchpadMenuTrace.record(acknowledged ? "inspection.menuAction" : "inspection.menuNoDispatch",
                                              fields: ["acknowledged": String(acknowledged)])
                    didDispatch(acknowledged)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
            LaunchpadMenuTrace.record("inspection.menuClick")
            button.performClick(nil)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
