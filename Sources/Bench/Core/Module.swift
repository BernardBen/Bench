import SwiftUI
import AppKit

// MARK: - Module identity

enum ModuleID: String, Codable, CaseIterable, Hashable, Identifiable {
    case clipboard
    case capture
    case mouse
    case windowTiling
    case battery
    case storage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clipboard: return "剪贴板"
        case .capture: return "截图"
        case .mouse: return "鼠标"
        case .windowTiling: return "窗口分屏"
        case .battery: return "电量监控"
        case .storage: return "空间管理"
        }
    }

    var subtitle: String {
        switch self {
        case .clipboard: return "历史、搜索与直达粘贴"
        case .capture: return "区域截图、标注与终端路径粘贴"
        case .mouse: return "平滑滚动、按键与手势"
        case .windowTiling: return "组合分屏、动态重排与整组还原"
        case .battery: return "蓝牙耳机、键盘与鼠标电量"
        case .storage: return "磁盘与 Swap 预警、清理与禁止更新"
        }
    }

    var icon: String {
        switch self {
        case .clipboard: return "doc.on.clipboard"
        case .capture: return "viewfinder"
        case .mouse: return "computermouse"
        case .windowTiling: return "rectangle.split.2x1"
        case .battery: return "battery.75"
        case .storage: return "internaldrive"
        }
    }

    var tint: Color { BenchTheme.tint(for: self) }
}

// MARK: - Module protocol

@MainActor
protocol BenchModule: AnyObject, Identifiable {
    var id: ModuleID { get }
    var isEnabled: Bool { get set }
    var statusText: String { get }
    var requiredPermissions: [PermissionKind] { get }

    func start()
    func stop()
    func refresh()
}

extension BenchModule {
    func refresh() {}
    var requiredPermissions: [PermissionKind] { [] }
}

// MARK: - Base module

@MainActor
class BaseModule: ObservableObject, BenchModule {
    let id: ModuleID
    private let persistEnabled: (Bool) -> Void
    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            persistEnabled(isEnabled)
            if isEnabled { start() } else { stop() }
        }
    }
    @Published private(set) var statusText: String = "未运行"

    var requiredPermissions: [PermissionKind] { [] }

    init(id: ModuleID, defaultEnabled: Bool) {
        self.id = id
        self.persistEnabled = { Defaults.setModuleEnabled(id, $0) }
        self.isEnabled = Defaults.moduleEnabled(id, default: defaultEnabled)
    }

    /// Explicit state/persistence boundary for isolated module tests.
    init(id: ModuleID, initiallyEnabled: Bool, onEnabledChange: @escaping (Bool) -> Void) {
        self.id = id
        self.persistEnabled = onEnabledChange
        self.isEnabled = initiallyEnabled
    }

    func start() {
        statusText = "运行中"
    }

    func stop() {
        statusText = "已暂停"
    }

    func refresh() {}

    func setStatus(_ text: String) {
        statusText = text
    }
}
