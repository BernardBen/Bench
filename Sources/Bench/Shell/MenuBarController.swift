import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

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
    private var captureItem: NSMenuItem?
    private var captureDynamicItems: [NSMenuItem] = []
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

        // Use DispatchQueue.main (not RunLoop.main) so live updates still fire while
        // the NSMenu is open in .eventTracking run loop mode.
        Publishers.CombineLatest(model.battery.$devices, model.battery.$isRefreshing)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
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

        let capture = NSMenuItem(title: "区域截图", action: #selector(startRegionCapture), keyEquivalent: "")
        capture.target = self
        capture.image = symbol("viewfinder")
        menu.addItem(capture)
        captureItem = capture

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
        captureItem?.isHidden = !model.capture.isEnabled
        if let captureItem {
            applyMenuShortcut(model.shortcuts.combo(for: .captureRegion), to: captureItem, enabled: model.capture.isEnabled)
        }
        rebuildCaptureDynamicMenuItems()
        launchpadItem?.isHidden = !model.launchpad.enabled
        toolsMenu?.items.forEach { item in
            guard let raw = item.representedObject as? String, let id = ModuleID(rawValue: raw) else { return }
            item.state = (model.module(id)?.isEnabled ?? false) ? .on : .off
        }
        if model.battery.isEnabled && model.battery.showInMenuBar {
            model.battery.refreshIfStale(maxAge: 1.5)
        }
        rebuildBatteryMenuSection()
    }

    private func refreshWindowTilingMenuItems() {
        guard let tilingMenu else { return }
        tilingMenu.removeAllItems()

        let pickerItem = NSMenuItem(title: "组合分屏（选择窗口）…", action: #selector(openSplitPickerMenu), keyEquivalent: "")
        pickerItem.target = self
        applyMenuShortcut(model.windowTiling.hotKeys.pickerCombo, to: pickerItem, enabled: true)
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
        applyMenuShortcut(
            model.windowTiling.hotKeys.restoreCombo,
            to: restoreItem,
            enabled: model.windowTiling.canRestoreSplit
        )
        tilingMenu.addItem(restoreItem)
    }

    private func applyMenuShortcut(_ combo: KeyCombo, to item: NSMenuItem, enabled: Bool) {
        if !combo.isDoubleTapModifier, let keyEq = Self.menuKeyEquivalent(for: combo.keyCode) {
            item.keyEquivalent = keyEq
            item.keyEquivalentModifierMask = Self.menuModifierMask(for: combo.carbonModifiers)
            item.attributedTitle = nil
            return
        }
        let menuFont = NSFont.menuFont(ofSize: 0)
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 220)]
        let result = NSMutableAttributedString(
            string: item.title,
            attributes: [
                .font: menuFont,
                .foregroundColor: enabled ? NSColor.labelColor : NSColor.disabledControlTextColor,
                .paragraphStyle: style
            ]
        )
        result.append(NSAttributedString(
            string: "\t\(combo.display)",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: menuFont.pointSize, weight: .regular),
                .foregroundColor: enabled ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor,
                .paragraphStyle: style
            ]
        ))
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
        item.attributedTitle = result
    }

    private static func menuModifierMask(for carbonModifiers: UInt32) -> NSEvent.ModifierFlags {
        var mask: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { mask.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { mask.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { mask.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { mask.insert(.command) }
        return mask
    }

    private static func menuKeyEquivalent(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "a"
        case kVK_ANSI_B: return "b"
        case kVK_ANSI_C: return "c"
        case kVK_ANSI_D: return "d"
        case kVK_ANSI_E: return "e"
        case kVK_ANSI_F: return "f"
        case kVK_ANSI_G: return "g"
        case kVK_ANSI_H: return "h"
        case kVK_ANSI_I: return "i"
        case kVK_ANSI_J: return "j"
        case kVK_ANSI_K: return "k"
        case kVK_ANSI_L: return "l"
        case kVK_ANSI_M: return "m"
        case kVK_ANSI_N: return "n"
        case kVK_ANSI_O: return "o"
        case kVK_ANSI_P: return "p"
        case kVK_ANSI_Q: return "q"
        case kVK_ANSI_R: return "r"
        case kVK_ANSI_S: return "s"
        case kVK_ANSI_T: return "t"
        case kVK_ANSI_U: return "u"
        case kVK_ANSI_V: return "v"
        case kVK_ANSI_W: return "w"
        case kVK_ANSI_X: return "x"
        case kVK_ANSI_Y: return "y"
        case kVK_ANSI_Z: return "z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Delete: return "\u{08}"
        case kVK_ForwardDelete: return String(UnicodeScalar(NSDeleteFunctionKey)!)
        case kVK_Return: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Escape: return "\u{1b}"
        case kVK_LeftArrow: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case kVK_RightArrow: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case kVK_UpArrow: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case kVK_DownArrow: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Grave: return "`"
        default: return nil
        }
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
            } else {
                // Keep normal and charging states calm & native in the menu bar (avoid neon systemGreen).
                levelColor = NSColor.secondaryLabelColor
            }
            result.append(NSAttributedString(
                string: "  \(label)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 0.5, weight: .regular),
                    .foregroundColor: levelColor
                ]
            ))
            if device.reading.isCharging,
               let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "充电中")?
                .withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 9.5, weight: .medium)
                        .applying(NSImage.SymbolConfiguration(paletteColors: [levelColor]))
                ) {
                let attachment = NSTextAttachment()
                attachment.image = bolt
                attachment.bounds = NSRect(x: 0, y: -0.8, width: bolt.size.width, height: bolt.size.height)
                result.append(NSAttributedString(string: " "))
                result.append(NSAttributedString(attachment: attachment))
            }
        }
        return result
    }

    @objc private func openBench() {
        NotificationCenter.default.post(name: .benchShowMain, object: nil)
    }

    @objc private func openClipboard() {
        model.toggleClipboard()
    }

    @objc private func startRegionCapture() {
        launchpadHandoff.request { [weak self] in self?.model.startRegionCapture() }
    }

    private func rebuildCaptureDynamicMenuItems() {
        for item in captureDynamicItems {
            if item.menu === menu {
                menu.removeItem(item)
            }
        }
        captureDynamicItems.removeAll()

        guard model.capture.isEnabled, let anchor = captureItem else { return }
        let baseIndex = menu.index(of: anchor)
        guard baseIndex >= 0 else { return }

        var additions: [NSMenuItem] = []
        if model.capture.isRecordingActive {
            let finishRec = NSMenuItem(title: "完成当前录屏", action: #selector(finishActiveRecordingMenu), keyEquivalent: "")
            finishRec.target = self
            finishRec.image = symbol("stop.circle.fill")
            additions.append(finishRec)

            let cancelRec = NSMenuItem(title: "取消当前录屏", action: #selector(cancelActiveRecordingMenu), keyEquivalent: "")
            cancelRec.target = self
            cancelRec.image = symbol("xmark.circle")
            additions.append(cancelRec)
        }
        if model.capture.isLongShotActive {
            let finishLong = NSMenuItem(title: "完成当前长截图", action: #selector(finishActiveLongShotMenu), keyEquivalent: "")
            finishLong.target = self
            finishLong.image = symbol("checkmark.circle")
            additions.append(finishLong)

            let cancelLong = NSMenuItem(title: "取消当前长截图", action: #selector(cancelActiveLongShotMenu), keyEquivalent: "")
            cancelLong.target = self
            cancelLong.image = symbol("xmark.circle")
            additions.append(cancelLong)
        }
        if model.capture.hasClickThroughPins {
            let restorePins = NSMenuItem(title: "解除全部贴图穿透", action: #selector(disableAllPinClickThroughMenu), keyEquivalent: "")
            restorePins.target = self
            restorePins.image = symbol("hand.raised")
            additions.append(restorePins)
        }
        let pinCount = model.capture.activePinCount
        if pinCount > 0 {
            let closePins = NSMenuItem(title: "关闭全部贴图（\(pinCount)）", action: #selector(closeAllPinsMenu), keyEquivalent: "")
            closePins.target = self
            closePins.image = symbol("pin.slash")
            additions.append(closePins)
        }

        for (offset, item) in additions.enumerated() {
            menu.insertItem(item, at: baseIndex + 1 + offset)
            captureDynamicItems.append(item)
        }
    }

    @objc private func finishActiveRecordingMenu() {
        model.capture.finishActiveRecording()
    }

    @objc private func cancelActiveRecordingMenu() {
        model.capture.cancelActiveRecording()
    }

    @objc private func finishActiveLongShotMenu() {
        model.capture.finishActiveLongShot()
    }

    @objc private func cancelActiveLongShotMenu() {
        model.capture.cancelActiveLongShot()
    }

    @objc private func disableAllPinClickThroughMenu() {
        model.capture.disableAllPinClickThrough()
    }

    @objc private func closeAllPinsMenu() {
        model.capture.closeAllPins()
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
