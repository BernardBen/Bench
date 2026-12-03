/// A presentation owns its main window and indicator. Indicator buttons remain
/// native, but its scroll stream must reach the same pager (including gesture end).
/// No event from another Bench window is admitted.
enum LaunchpadWindowInputScope {
    static func accepts(isMain: Bool, isIndicator: Bool, isScroll: Bool) -> Bool {
        isMain || (isIndicator && isScroll)
    }
}
