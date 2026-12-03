import AppKit

/// The current-Space overlay owns system UI only while active and key.
/// Use full hiding, not edge-reveal auto hiding; the host restores the exact
/// previously saved options on dismissal. No app switching restrictions apply.
enum LaunchpadSystemUIPolicy {
    static let presentationOptions: NSApplication.PresentationOptions = [.hideDock, .hideMenuBar]

    /// Presentation flags can report hidden while a per-display menu is still
    /// drawn. Cover menu/status items on this overlay's screen as well, using
    /// the smallest level above both. Space membership remains separately managed.
    static let windowLevel = NSWindow.Level(rawValue:
        max(NSWindow.Level.mainMenu.rawValue, NSWindow.Level.statusBar.rawValue) + 1)

    /// Bounded, explicit Preview-inspection control; normal launches never use it.
    static func inspectionWindowLevel(arguments: [String], isPreview: Bool, isInspection: Bool) -> NSWindow.Level? {
        guard isPreview, isInspection,
              let flag = arguments.firstIndex(of: "--preview-overlay-level"),
              arguments.indices.contains(flag + 1), let raw = Int(arguments[flag + 1]) else { return nil }
        let allowed = [NSWindow.Level.floating.rawValue, NSWindow.Level.mainMenu.rawValue,
                       NSWindow.Level.statusBar.rawValue, windowLevel.rawValue]
        guard allowed.contains(raw) else { return nil }
        return NSWindow.Level(rawValue: raw)
    }
}
