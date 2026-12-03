import Foundation

/// Mapping-only persistence boundary. The injected form lets the real module and
/// picker bindings be exercised without reading or writing live preferences.
struct MouseActionPersistence {
    var loadButtons: () -> [String: String]
    var saveButtons: ([String: String]) -> Void
    var loadGestures: () -> [String: String]
    var saveGestures: ([String: String]) -> Void

    static var live: MouseActionPersistence {
        MouseActionPersistence(
            loadButtons: { Defaults.mouseButtonActions },
            saveButtons: { Defaults.mouseButtonActions = $0 },
            loadGestures: { Defaults.mouseGestureActions },
            saveGestures: { Defaults.mouseGestureActions = $0 }
        )
    }
}

/// Read-only detection, including the original Logi Options and its background
/// agent. Multiple processes from one tool should produce only one warning.
enum MouseToolConflicts {
    static func names(for bundleIDs: [String]) -> [String] {
        let running = Set(bundleIDs)
        let tools: [(String, Set<String>)] = [
            ("Logi Options", ["com.logitech.Logi-Options", "com.logitech.manager.daemon"]),
            ("Logi Options+", ["com.logi.optionsplus", "com.logi.logioptionsplus"]),
            ("LinearMouse", ["com.linsun.LinearMouse"]),
            ("Mac Mouse Fix", ["com.nuebling.mac-mouse-fix"])
        ]
        return tools.compactMap { name, ids in running.isDisjoint(with: ids) ? nil : name }
    }
}

/// Saving a mapping is independent of whether the runtime can execute it.
enum MouseConfigurationStatus: Equatable {
    case disabled
    case awaitingAccessibility
    case listenerUnavailable
    case active

    init(isEnabled: Bool, accessibilityGranted: Bool, tapInstalled: Bool) {
        if !isEnabled {
            self = .disabled
        } else if !accessibilityGranted {
            self = .awaitingAccessibility
        } else if !tapInstalled {
            self = .listenerUnavailable
        } else {
            self = .active
        }
    }

    var text: String {
        switch self {
        case .disabled: return "已保存，启用后生效"
        case .awaitingAccessibility: return "等待辅助功能授权"
        case .listenerUnavailable: return "监听未就绪"
        case .active: return "监听已启动"
        }
    }
}
