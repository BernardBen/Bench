import AppKit

/// Observation only: records real notifications from this process, never emits
/// them to manufacture activation or key-window evidence.
@MainActor
final class PreviewLifecycleEvidence {
    private(set) var events: [[String: Any]] = []
    private var observers: [NSObjectProtocol] = []
    private let session: () -> UUID?

    init(session: @escaping () -> UUID? = { nil }) { self.session = session }

    func start() {
        guard observers.isEmpty else { return }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    var event: [String: Any] = ["notification": note.name.rawValue,
                                                "uptime": ProcessInfo.processInfo.systemUptime,
                                                "applicationActive": NSApp.isActive]
                    if let window = note.object as? NSWindow {
                        guard let id = window.identifier?.rawValue,
                              id == "BenchLaunchpad" || id == "BenchSettings" else { return }
                        event["windowIdentifier"] = id
                        event["windowNumber"] = window.windowNumber
                        event["isKey"] = window.isKeyWindow
                    }
                    if let id = self.session() { event["launchpadSession"] = id.uuidString }
                    self.events.append(event)
                }
            })
        }
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}
