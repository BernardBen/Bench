import AppKit

/// Launchpad is a temporary overlay for the Space from which it was opened.
/// Normal-level managed windows participate in the owning Space. Do not use
/// `.stationary`: AppKit defines it as a desktop-like window unaffected by
/// Mission Control, which is not local-Space ownership.
enum LaunchpadSpacePolicy {
    static let mainWindowBehavior: NSWindow.CollectionBehavior = [.managed]
    static let indicatorWindowBehavior: NSWindow.CollectionBehavior = [.managed]

    static func shouldDismiss(windowIsOnActiveSpace: Bool) -> Bool {
        !windowIsOnActiveSpace
    }
}
