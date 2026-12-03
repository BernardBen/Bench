import SwiftUI
import AppKit

func benchLog(_ message: String) {
    guard ProcessInfo.processInfo.environment["BENCH_DEBUG"] != nil else { return }
    let line = "[\(Date())] \(message)\n"
    let url = URL(fileURLWithPath: "/tmp/bench-debug.log")
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

@main
enum BenchLauncher {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        BenchLauncher.retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    static var retainedDelegate: AppDelegate?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var windowController: MainWindowController?
    private var menuBar: MenuBarController?
    private var visibilityObserver: NSObjectProtocol?
    private var toggleObserver: NSObjectProtocol?
    private let reminderPresenter = ForegroundReminderPresenter()

    func applicationWillFinishLaunching(_ notification: Notification) {
        if !RuntimeConfiguration.isUIInspection { reminderPresenter.installIfNeeded() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Defaults.appearanceMode.apply()
        menuBar = MenuBarController(model: model)
        model.activate()
        DockIntegration.reconcile(launchpadEnabled: model.launchpad.enabled,
                                  dockVisible: model.launchpad.launchpadDockVisible)

        if ProcessInfo.processInfo.arguments.contains("--launchpad") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.model.toggleLaunchpad()
            }
        }

        visibilityObserver = NotificationCenter.default.addObserver(
            forName: .benchShowMain,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Settings/explicit navigation: the status-menu handoff has already
            // left tracking mode. Do not merely order an inactive app's window.
            MainActor.assumeIsolated { self?.showRequestedMain() }
        }

        toggleObserver = NotificationCenter.default.addObserver(
            forName: .benchToggleMain, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleMain() }
        }

        if PreviewSettingsFocusInspection.startIfRequested(model: model, menuBar: menuBar) { return }
        if PreviewLaunchpadMenuInspection.startIfRequested(model: model, trigger: { [weak self] acknowledge in
            guard let menuBar = self?.menuBar else { acknowledge(false); return }
            menuBar.performLaunchpadMenuInspection(didDispatch: acknowledge)
        }) { return }
        if PreviewUIInspection.startIfRequested(model: model,
                                                showMain: { [weak self] in self?.showMain() },
                                                hideMain: { [weak self] in self?.windowController?.hide() }) {
            return
        }
        if !Defaults.hasCompletedOnboarding || Defaults.openMainWindowOnLaunch {
            showMain()
        }
    }

    func showMain() {
        if windowController == nil {
            windowController = MainWindowController(model: model)
        }
        windowController?.show()
    }

    private func showRequestedMain() {
        if windowController == nil { windowController = MainWindowController(model: model) }
        windowController?.showFromUserAction()
    }

    func applicationDidResignActive(_ notification: Notification) {
        windowController?.cancelPendingShow()
    }

    func toggleMain() {
        if windowController == nil { windowController = MainWindowController(model: model) }
        windowController?.toggle()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handle(url) }
    }

    func handle(_ url: URL) {
        guard url.scheme == RuntimeConfiguration.urlScheme else { return }
        let route = url.host ?? url.path.replacingOccurrences(of: "/", with: "")
        switch route {
        case "clipboard":
            model.toggleClipboard()
        case "mouse":
            model.openModule(.mouse)
        case "window-tiling":
            model.openModule(.windowTiling)
        case "tile":
            let segments = url.path
                .split(separator: "/")
                .map(String.init)
            if segments.first?.lowercased() == "restore" {
                model.windowTiling.restoreLastSplit()
            } else if segments.first?.lowercased() == "picker" {
                let preset = segments.count > 1 ? WindowSplitPreset.fromRoute(segments[1]) : nil
                model.windowTiling.openSplitPicker(preset: preset)
            } else if segments.isEmpty {
                model.windowTiling.openSplitPicker()
            }
            return
        case "battery":
            model.openModule(.battery)
        case "launchpad":
            model.toggleLaunchpad()
        case "settings":
            model.open(.settings)
        case "permissions":
            model.open(.permissions)
        case "shortcuts":
            model.open(.shortcuts)
        case "toggle-smooth":
            model.toggleSmoothScrolling()
        case "show":
            model.open(.settings)
        default:
            return
        }
        benchLog("handled url \(url.absoluteString)")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        if let id = LaunchpadActivationReopen.request(in: event, marker: LaunchpadActivationReopen.settingsMarker) {
            // Also consume stale marked reopens: they are never user Dock clicks.
            windowController?.resumeShow(id)
            return false
        }
        if let id = LaunchpadActivationReopen.request(in: event) {
            LaunchpadMenuTrace.record("activation.selfReopen", fields: ["request": id.uuidString])
            model.launchpad.resumeLaunchpadActivation()
            return false
        }
        // Dock-click routing. With the Launchpad Dock presence on, the Dock
        // tile *is* the Launchpad entry, so a reopen shows the launchpad even
        // when the system Launchpad app exists. Keep the legacy behavior
        // (regular policy when Bench replaced a missing system Launchpad).
        if model.launchpad.enabled, model.launchpad.launchpadDockVisible {
            model.toggleLaunchpad()
        } else if model.launchpad.enabled, !DockIntegration.hasSystemLaunchpad {
            model.toggleLaunchpad()
        } else {
            showMain()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        if let toggleObserver { NotificationCenter.default.removeObserver(toggleObserver) }
        windowController?.shutdown()
        model.shutdown()
    }
}
