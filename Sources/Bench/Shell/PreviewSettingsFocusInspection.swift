import AppKit
import CoreGraphics

/// Opt-in Preview-only assertion against a separate, empty, normal-level test window.
/// Reads window numbers/order, not screenshots, window titles or user input.
@MainActor
enum PreviewSettingsFocusInspection {
    static var isRequested: Bool {
        RuntimeConfiguration.isUIInspection && ProcessInfo.processInfo.arguments.contains("--preview-settings-focus-check")
    }

    static func startIfRequested(model: AppModel, menuBar: MenuBarController?) -> Bool {
        guard isRequested, let directory = PreviewUIInspection.requestedDirectory(arguments: ProcessInfo.processInfo.arguments, isPreview: true) else { return false }
        Task { @MainActor in
            var cases: [[String: Any]] = [], errorText: String?
            @MainActor func failure(_ s: String) -> NSError { NSError(domain: "Bench.SettingsFocus", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }
            @MainActor func check(_ b: Bool, _ s: String) throws { if !b { throw failure(s) } }
            @MainActor func wait(_ label: String, _ condition: @MainActor () -> Bool) async throws {
                let end = ProcessInfo.processInfo.systemUptime + 7
                while !condition() {
                    if ProcessInfo.processInfo.systemUptime >= end { throw failure(label) }
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            let settings: @MainActor () -> NSWindow? = { NSApp.windows.first { $0.identifier?.rawValue == "BenchSettings" && $0.delegate != nil } }
            let pid = ProcessInfo.processInfo.processIdentifier
            @MainActor func frontPID() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1 }
            // WindowServer returns on-screen windows in front-to-back order.
            @MainActor func ownWindowAhead(_ w: NSWindow, of external: pid_t) -> Bool {
                guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                      let ownIndex = list.firstIndex(where: { ($0[kCGWindowNumber as String] as? Int) == w.windowNumber && ($0[kCGWindowOwnerPID as String] as? Int32) == pid }),
                      let otherIndex = list.firstIndex(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == external && ($0[kCGWindowLayer as String] as? Int) == 0 })
                else { return false }
                return ownIndex < otherIndex
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                try check(session != nil && (session?["CGSSessionScreenIsLocked"] as? Bool) != true && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow", "console locked or unavailable")
                try check(model.allModules.allSatisfy { !$0.isEnabled }, "background modules enabled")
                guard let menuBar, let other = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.bench.settings-focus-fixture").first, let url = other.bundleURL else { throw failure("controlled external window fixture required") }
                model.showOnboarding = false
                @MainActor func bringOtherForward() async throws {
                    let config = NSWorkspace.OpenConfiguration(); config.activates = true
                    config.createsNewApplicationInstance = false; config.allowsRunningApplicationSubstitution = false; config.addsToRecentItems = false
                    let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                    try check(opened.processIdentifier == other.processIdentifier, "unexpected external app")
                    try await wait("external window did not gain focus") { frontPID() == other.processIdentifier && !NSApp.isActive }
                }
                var lastNumber: Int?
                for scenario in ["initial", "existing-behind", "minimized", "after-close"] {
                    if scenario == "minimized", let w = settings() {
                        w.miniaturize(nil); try await wait("minimize setup failed") { w.isMiniaturized }
                    } else if scenario == "after-close", let w = settings() {
                        w.close(); try await wait("close setup failed") { settings() == nil }
                    }
                    try await bringOtherForward()
                    if scenario == "existing-behind", let w = settings() {
                        try check(w.isVisible && !w.isMiniaturized && !ownWindowAhead(w, of: other.processIdentifier), "existing window not behind external fixture")
                    }
                    let entry = cases.count
                    cases.append(["scenario": scenario, "externalFrontBefore": frontPID() == other.processIdentifier])
                    var sent: Bool?
                    menuBar.performSettingsMenuInspection { sent = $0 }
                    try await wait("menu did not acknowledge Settings") { sent != nil }
                    cases[entry]["menuDispatchAcknowledged"] = sent == true
                    try check(sent == true, "Settings menu item not dispatched")
                    @MainActor func ready() -> Bool {
                        guard let w = settings() else { return false }
                        return frontPID() == pid && NSApp.isActive && NSApp.keyWindow === w && w.isVisible && w.isKeyWindow && !w.isMiniaturized && w.level == .normal && w.isOnActiveSpace && ownWindowAhead(w, of: other.processIdentifier)
                    }
                    try await wait("Settings did not become the foreground key window") { ready() }
                    try await Task.sleep(for: .milliseconds(450))
                    try check(ready(), "menu teardown reclaimed foreground")
                    guard let w = settings() else { throw failure("Settings disappeared") }
                    if scenario == "existing-behind" || scenario == "minimized" { try check(w.windowNumber == lastNumber, "duplicate settings window") }
                    lastNumber = w.windowNumber
                    cases[entry]["windowNumber"] = w.windowNumber; cases[entry]["foregroundPID"] = frontPID()
                    cases[entry]["active"] = NSApp.isActive; cases[entry]["key"] = w.isKeyWindow; cases[entry]["level"] = w.level.rawValue; cases[entry]["aboveExternalWindow"] = ownWindowAhead(w, of: other.processIdentifier)
                    try await bringOtherForward()
                    try await Task.sleep(for: .milliseconds(500))
                    try check(w.isVisible && !w.isKeyWindow && !NSApp.isActive && frontPID() == other.processIdentifier && !ownWindowAhead(w, of: other.processIdentifier), "Bench retained or reclaimed foreground")
                    cases[entry]["yieldsToExternalWindow"] = true
                }
            } catch { errorText = error.localizedDescription }
            let report: [String: Any] = ["passed": errorText == nil && cases.count == 4, "error": errorText as Any? ?? NSNull(), "cases": cases, "pid": pid, "finalFrontPID": frontPID(), "finalActive": NSApp.isActive, "finalKey": settings()?.isKeyWindow ?? false, "normalLevel": settings()?.level == .normal, "physicalInputTested": false]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("settings-focus-inspection.json"), options: .atomic) } catch { NSLog("Settings inspection report: %@", error.localizedDescription) }
            NSApp.terminate(nil)
        }
        return true
    }
}
