import Foundation

/// A closed menu and an unwound tracking loop are distinct boundaries. Observe
/// both when tracking notifications are available, then open only in default
/// run-loop mode (main.async alone is not mode-scoped). No delay or polling.
@MainActor
final class LaunchpadMenuActionHandoff {
    private let cancelTracking: @MainActor () -> Void
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let open: @MainActor () -> Void
    private var isMenuOpen = false
    private var isSystemTracking = false
    private var pending: (id: UUID, action: @MainActor () -> Void)?
    private var scheduled: UUID?

    init(cancelTracking: @escaping @MainActor () -> Void,
         schedule: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { action in
             RunLoop.main.perform(inModes: [.default]) {
                 MainActor.assumeIsolated { action() }
             }
         },
         open: @escaping @MainActor () -> Void) {
        self.cancelTracking = cancelTracking
        self.schedule = schedule
        self.open = open
    }

    func menuWillOpen() {
        isMenuOpen = true
        pending = nil
        scheduled = nil
    }

    func menuDidClose() {
        isMenuOpen = false
        enqueueIfReady()
    }

    // Only notifications belonging to this status menu's root are forwarded.
    // Other menus must neither release nor hold this request.
    func menuDidBeginTracking() { isSystemTracking = true }

    func menuDidEndTracking() {
        isSystemTracking = false
        enqueueIfReady()
    }

    /// Only the last chosen action runs. Settings needs the same tracking
    /// boundary as Launchpad, without toggling Launchpad as a side effect.
    func request(then action: (@MainActor () -> Void)? = nil) {
        pending = (UUID(), action ?? open)
        // Cancellation can synchronously deliver close/end, so own the request first.
        cancelTracking()
        enqueueIfReady()
    }

    private func enqueueIfReady() {
        guard !isMenuOpen, !isSystemTracking, let token = pending?.id, scheduled != token else { return }
        scheduled = token
        schedule { [weak self] in
            guard let self, let pending = self.pending, pending.id == token, self.scheduled == token else { return }
            // If a tracking notification arrived after scheduling, let its end
            // enqueue this same request again instead of dropping or opening it early.
            self.scheduled = nil
            guard !self.isMenuOpen, !self.isSystemTracking else { return }
            self.pending = nil
            LaunchpadMenuTrace.record("menu.defaultHandoff", fields: ["request": token.uuidString])
            pending.action()
        }
    }
}
