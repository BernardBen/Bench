import AppKit

/// Menu visibility belongs to the active Launchpad presentation, not the app
/// that happened to be frontmost when a Dock/menu/shortcut request arrived.
/// No presentationOptions (which would also alter Dock visibility), window-level
/// escalation, activation-policy flips, timer, or focus retry is involved.
@MainActor
final class LaunchpadMenuBarSession {
    private let isAppActive: @MainActor () -> Bool
    private let isVisible: @MainActor () -> Bool
    private let setVisible: @MainActor (Bool) -> Void
    private let afterTracking: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var session: UUID?
    private var originalVisibility: Bool?
    private var pendingCorrection: UUID?

    init(isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive },
         isVisible: @escaping @MainActor () -> Bool = { NSMenu.menuBarVisible() },
         setVisible: @escaping @MainActor (Bool) -> Void = { NSMenu.setMenuBarVisible($0) },
         afterTracking: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
             // A menu action may still be inside eventTracking mode. Perform
             // once after it returns to normal event processing, with no delay.
             RunLoop.main.perform(inModes: [.default]) {
                 MainActor.assumeIsolated { work() }
             }
         }) {
        self.isAppActive = isAppActive
        self.isVisible = isVisible
        self.setVisible = setVisible
        self.afterTracking = afterTracking
    }

    func begin(session: UUID) {
        end()
        self.session = session
    }

    /// Called after initial activation and from didBecomeActive. Never sample or
    /// change another foreground application's menu bar before Bench is active.
    func activate(session: UUID) {
        guard self.session == session, isAppActive() else {
            LaunchpadMenuTrace.record("visibility.activationSkipped", session: session,
                                    fields: ["currentSession": String(self.session == session)])
            return
        }
        if originalVisibility == nil { originalVisibility = isVisible() }
        LaunchpadMenuTrace.record("visibility.activate", session: session)
        hideIfNeeded()
        let token = UUID()
        pendingCorrection = token
        afterTracking { [weak self] in
            guard let self, self.session == session, self.pendingCorrection == token,
                  self.isAppActive() else { return }
            self.pendingCorrection = nil
            LaunchpadMenuTrace.record("visibility.defaultCorrection", session: session)
            self.hideIfNeeded()
        }
    }

    /// Invalidate before restoring: a queued menu-tracking callback cannot hide
    /// the menu again after Escape, deactivation, shutdown, or a fast reopen.
    func end() {
        let original = originalVisibility
        let closingSession = session
        session = nil
        originalVisibility = nil
        pendingCorrection = nil
        if let original, isVisible() != original {
            LaunchpadMenuTrace.record("visibility.restore.before", session: closingSession,
                                    fields: ["target": String(original)])
            setVisible(original)
            LaunchpadMenuTrace.record("visibility.restore.after", session: closingSession)
        }
    }

    private func hideIfNeeded() {
        guard isVisible() else {
            LaunchpadMenuTrace.record("visibility.hide.skipped", session: session,
                                    fields: ["reason": "getterAlreadyHidden"])
            return
        }
        LaunchpadMenuTrace.record("visibility.hide.before", session: session)
        setVisible(false)
        LaunchpadMenuTrace.record("visibility.hide.after", session: session)
    }
}
