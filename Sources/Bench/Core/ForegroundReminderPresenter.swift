import UserNotifications

/// The OS chooses actual delivery style (including Focus). In the foreground,
/// opt in only for our Bluetooth battery alerts and a user's explicit test notification.
final class ForegroundReminderPresenter: NSObject, UNUserNotificationCenterDelegate {
    @MainActor func installIfNeeded() {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = self }
    }

    static func options(for id: String) -> UNNotificationPresentationOptions {
        guard id.hasPrefix("bt-battery-")
                || id.hasPrefix("storage-")
                || id == "bench-permissions-test" else { return [] }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.options(for: notification.request.identifier))
    }
}
