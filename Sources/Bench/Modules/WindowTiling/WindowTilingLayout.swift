import Foundation
import CoreGraphics
import Carbon.HIToolbox

enum WindowTilingShortcutKind: String, CaseIterable, Identifiable, Codable {
    case splitPicker
    case restoreSplit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .splitPicker: return "组合分屏"
        case .restoreSplit: return "还原上次分屏"
        }
    }

    var subtitle: String {
        switch self {
        case .splitPicker: return "呼出分屏浮层，选择布局与 2–3 个窗口"
        case .restoreSplit: return "将当前或最近一组分屏窗口全部恢复至分屏前位置"
        }
    }

    var defaultKeyCode: UInt32 {
        switch self {
        case .splitPicker: return UInt32(kVK_ANSI_G)
        case .restoreSplit: return UInt32(kVK_Delete)
        }
    }

    var icon: String {
        switch self {
        case .splitPicker: return "rectangle.split.2x1"
        case .restoreSplit: return "arrow.uturn.backward"
        }
    }

    var defaultCombo: KeyCombo {
        KeyCombo(keyCode: defaultKeyCode, carbonModifiers: UInt32(optionKey | cmdKey))
    }
}

enum WindowTilingGap: Int, CaseIterable, Identifiable {
    case none = 0
    case compact = 6
    case relaxed = 10

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .none: return "贴边"
        case .compact: return "紧凑 6pt"
        case .relaxed: return "宽松 10pt"
        }
    }

    var cgFloat: CGFloat { CGFloat(rawValue) }
}

struct WindowTilingScreen: Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
}

enum WindowTilingLayout {
    static func axRect(fromAppKit rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    static func appKitRect(fromAX rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    static func screen(
        containingAXRect axRect: CGRect,
        screens: [WindowTilingScreen],
        primaryScreenHeight: CGFloat
    ) -> WindowTilingScreen? {
        guard !screens.isEmpty else { return nil }
        let appKit = appKitRect(fromAX: axRect, primaryScreenHeight: primaryScreenHeight)

        var bestScreen: WindowTilingScreen?
        var bestArea: CGFloat = 0
        for candidate in screens {
            let intersection = appKit.intersection(candidate.frame)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestScreen = candidate
            }
        }
        if let bestScreen {
            return bestScreen
        }

        let center = CGPoint(x: appKit.midX, y: appKit.midY)
        if let byCenter = screens.first(where: { $0.frame.contains(center) }) {
            return byCenter
        }
        return screens.first
    }

    private static let excludedSubroles: Set<String> = [
        "AXSystemDialog",
        "AXSheet",
        "AXFloatingWindow",
        "AXSystemFloatingWindow",
        "AXDrawer",
        "AXHelpTag",
        "AXMenu",
        "AXPopover"
    ]

    static func supportsSubrole(_ subrole: String?) -> Bool {
        guard let subrole, !subrole.isEmpty else { return true }
        return !excludedSubroles.contains(subrole)
    }

    static func approxEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 24) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }
}
