import Foundation
import SwiftUI
import AppKit
import Carbon.HIToolbox

enum MouseAction: String, CaseIterable, Identifiable {
    case none
    case middleClick
    case back
    case forward
    case copy
    case paste
    case missionControl
    case spaceLeft
    case spaceRight
    case appExpose
    case showDesktop
    case launchpad
    case toggleClipboard
    case toggleSmooth
    case openBench

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "保持原始功能"
        case .middleClick: return "中键点击"
        case .back: return "返回"
        case .forward: return "前进"
        case .copy: return "复制"
        case .paste: return "粘贴"
        case .missionControl: return "调度中心"
        case .spaceLeft: return "上一个桌面"
        case .spaceRight: return "下一个桌面"
        case .appExpose: return "显示所有窗口"
        case .showDesktop: return "显示桌面"
        case .launchpad: return "启动台"
        case .toggleClipboard: return "打开剪贴板"
        case .toggleSmooth: return "切换平滑滚动"
        case .openBench: return "打开工作台"
        }
    }

    var icon: String {
        switch self {
        case .none: return "minus"
        case .middleClick: return "computermouse"
        case .back: return "chevron.left"
        case .forward: return "chevron.right"
        case .copy: return "doc.on.doc"
        case .paste: return "doc.on.clipboard"
        case .missionControl: return "rectangle.3.group"
        case .spaceLeft: return "arrow.left.square"
        case .spaceRight: return "arrow.right.square"
        case .appExpose: return "square.grid.2x2"
        case .showDesktop: return "menubar.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .toggleClipboard: return "doc.on.clipboard"
        case .toggleSmooth: return "wind"
        case .openBench: return "macwindow"
        }
    }
}

enum MouseButtonID: String, CaseIterable, Identifiable {
    case middle
    case back
    case forward
    case extra1
    case extra2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .middle: return "中键"
        case .back: return "后侧键"
        case .forward: return "前侧键"
        case .extra1: return "额外键 1"
        case .extra2: return "额外键 2"
        }
    }

    var detail: String {
        switch self {
        case .middle: return "滚轮按下"
        case .back: return "拇指后方按键"
        case .forward: return "拇指前方按键"
        case .extra1: return "厂商扩展键"
        case .extra2: return "厂商扩展键"
        }
    }

    var eventButton: Int64 {
        switch self {
        case .middle: return 2
        case .back: return 3
        case .forward: return 4
        case .extra1: return 5
        case .extra2: return 6
        }
    }

    static func from(eventButton: Int64) -> MouseButtonID? {
        MouseButtonID.allCases.first { $0.eventButton == eventButton }
    }
}

enum MouseGestureDirection: String, CaseIterable, Identifiable {
    case up
    case down
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .up: return "上滑"
        case .down: return "下滑"
        case .left: return "左滑"
        case .right: return "右滑"
        }
    }

    var icon: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }
}

/// The UI and event tap must agree: missing/unknown mappings preserve native input.
/// Keep the persisted action raw values (including explicit Space mappings) unchanged.
enum MouseActionResolver {
    static func action(for button: MouseButtonID, in actions: [String: String]) -> MouseAction {
        MouseAction(rawValue: actions[button.rawValue] ?? "") ?? .none
    }

    static func action(forEventButton button: Int64, in actions: [String: String]) -> MouseAction? {
        guard let id = MouseButtonID.from(eventButton: button) else { return nil }
        return action(for: id, in: actions)
    }

    static func action(for direction: MouseGestureDirection, in actions: [String: String]) -> MouseAction {
        MouseAction(rawValue: actions[direction.rawValue] ?? "") ?? .none
    }
}

enum MouseActionRunner {
    static let magic: Int64 = 0x4245_4E43 // BENC

    static func perform(_ action: MouseAction) {
        switch action {
        case .none:
            return
        case .middleClick:
            postMiddleClick()
        case .back:
            postKey(kVK_ANSI_LeftBracket, flags: .maskCommand, tap: .cgSessionEventTap)
        case .forward:
            postKey(kVK_ANSI_RightBracket, flags: .maskCommand, tap: .cgSessionEventTap)
        case .copy:
            postKey(kVK_ANSI_C, flags: .maskCommand, tap: .cgSessionEventTap)
        case .paste:
            postKey(kVK_ANSI_V, flags: .maskCommand, tap: .cgSessionEventTap)
        case .missionControl:
            postKey(kVK_UpArrow, flags: [.maskControl, .maskSecondaryFn], tap: .cghidEventTap)
        case .spaceLeft:
            postKey(kVK_LeftArrow, flags: [.maskControl, .maskSecondaryFn], tap: .cghidEventTap)
        case .spaceRight:
            postKey(kVK_RightArrow, flags: [.maskControl, .maskSecondaryFn], tap: .cghidEventTap)
        case .appExpose:
            postKey(kVK_DownArrow, flags: [.maskControl, .maskSecondaryFn], tap: .cghidEventTap)
        case .showDesktop:
            postKey(kVK_F11, flags: [.maskSecondaryFn], tap: .cghidEventTap)
        case .launchpad:
            NotificationCenter.default.post(name: .benchLaunchpadRequest, object: nil)
        case .toggleClipboard:
            NotificationCenter.default.post(name: .benchToggleClipboard, object: nil)
        case .toggleSmooth:
            NotificationCenter.default.post(name: .benchToggleSmooth, object: nil)
        case .openBench:
            NotificationCenter.default.post(name: .benchShowMain, object: nil)
        }
    }

    static func postKey(_ code: Int, flags: CGEventFlags, tap: CGEventTapLocation = .cgSessionEventTap) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: tap)
        up?.post(tap: tap)
    }

    static func postMiddleClick() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let location = CGEvent(source: nil)?.location ?? NSEvent.mouseLocation
        let down = CGEvent(mouseEventSource: source, mouseType: .otherMouseDown, mouseCursorPosition: location, mouseButton: .center)
        let up = CGEvent(mouseEventSource: source, mouseType: .otherMouseUp, mouseCursorPosition: location, mouseButton: .center)
        down?.setIntegerValueField(.eventSourceUserData, value: magic)
        up?.setIntegerValueField(.eventSourceUserData, value: magic)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

extension Notification.Name {
    static let benchToggleClipboard = Notification.Name("BenchToggleClipboard")
    static let benchToggleSmooth = Notification.Name("BenchToggleSmooth")
}
