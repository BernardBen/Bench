import Foundation
import AppKit
import UserNotifications
import ServiceManagement

enum BenchNotify {
    enum Delivery: Equatable {
        case accepted, denied, notDetermined, unavailable, cancelled
        case failed(String)
    }

    /// Submission only. Never requests authorization; acceptance doesn't promise a banner.
    @MainActor static func send(
        title: String, body: String, id: String = UUID().uuidString,
        ifCurrent: @escaping @MainActor () -> Bool = { true },
        completion: @escaping @MainActor (Delivery) -> Void = { _ in }
    ) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            Task { @MainActor in
                submitIfAuthorized(settings.authorizationStatus, ifCurrent: ifCurrent, enqueue: { reply in
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = body
                    content.sound = .default
                    center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                        Task { @MainActor in reply(error) }
                    }
                }, completion: completion)
            }
        }
    }

    /// Keep the last eligibility check and the actual add on the same main-actor turn.
    /// This seam also exercises denials and late add errors without contacting macOS.
    @MainActor static func submitIfAuthorized(
        _ authorization: UNAuthorizationStatus, ifCurrent: () -> Bool,
        enqueue: (@escaping @MainActor (Error?) -> Void) -> Void,
        completion: @escaping @MainActor (Delivery) -> Void
    ) {
        switch authorization {
        case .authorized, .provisional: break
        case .denied: completion(.denied); return
        case .notDetermined: completion(.notDetermined); return
        default: completion(.unavailable); return
        }
        guard ifCurrent() else { completion(.cancelled); return }
        enqueue { error in
            guard let error = error as NSError? else { completion(.accepted); return }
            if error.domain == UNErrorDomain && error.code == UNError.Code.notificationsNotAllowed.rawValue {
                completion(.denied)
            } else {
                completion(.failed("\(error.localizedDescription)（\(error.domain) \(error.code)）"))
            }
        }
    }
}

enum LaunchAtLoginStatus: Equatable {
    case enabled
    case requiresApproval
    case disabled
    case unavailable

    var label: String {
        switch self {
        case .enabled: return "已开启"
        case .requiresApproval: return "需在系统设置批准"
        case .disabled: return "未开启"
        case .unavailable: return "需放应用目录"
        }
    }
}

enum LaunchAtLogin {
    static var status: LaunchAtLoginStatus {
        resolveStatus(serviceStatus: SMAppService.mainApp.status, bundlePath: Bundle.main.bundlePath)
    }

    static func resolveStatus(serviceStatus: SMAppService.Status, bundlePath: String) -> LaunchAtLoginStatus {
        switch serviceStatus {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound:
            let userApps = (NSHomeDirectory() as NSString).appendingPathComponent("Applications") + "/"
            let inApps = bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(userApps)
            return inApps ? .disabled : .unavailable
        @unknown default: return .disabled
        }
    }

    static var isEnabled: Bool {
        status == .enabled || status == .requiresApproval
    }

    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
            }
            return true
        } catch {
            return false
        }
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension Notification.Name {
    static let benchToast = Notification.Name("BenchToast")
    static let benchShowMain = Notification.Name("BenchShowMain")
    static let benchToggleMain = Notification.Name("BenchToggleMain")
    static let benchLaunchpadRequest = Notification.Name("com.ben.bench.launchpad")
    static let benchMouseStatusChanged = Notification.Name("BenchMouseStatusChanged")
    static let benchMenuBarVisibilityChanged = Notification.Name("BenchMenuBarVisibilityChanged")
}
