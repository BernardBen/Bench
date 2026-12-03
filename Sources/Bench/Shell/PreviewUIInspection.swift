import AppKit
import SwiftUI
import CoreGraphics

/// Explicit, Preview-only smoke inspection. No AX, screen capture, global input,
/// notification requests, or background modules. Only this application's views
/// are rendered and only its event queue receives synthetic test input.
@MainActor
enum PreviewUIInspection {
    static func requestedDirectory(arguments: [String], isPreview: Bool) -> URL? {
        guard RuntimeConfiguration.uiInspectionEnabled(isPreview: isPreview, arguments: arguments),
              let flag = arguments.firstIndex(of: "--preview-ui-check") else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
    }

    @discardableResult
    static func startIfRequested(model: AppModel, showMain: @escaping () -> Void,
                                 hideMain: @escaping () -> Void) -> Bool {
        guard let directory = requestedDirectory(arguments: ProcessInfo.processInfo.arguments,
                                                  isPreview: RuntimeConfiguration.isPreview) else { return false }
        Task { @MainActor in
            var observations: [[String: Any]] = []
            let environment = environmentSnapshot()
            let menuBarInitiallyVisible = NSMenu.menuBarVisible()
            let lifecycle = PreviewLifecycleEvidence(session: { [weak model] in model?.launchpad.presentation.id })
            lifecycle.start()
            defer { lifecycle.stop() }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard !environment.preventsForegroundInspection else {
                    throw InspectionError.failed("requires-unlocked-console: no foreground inspection attempted")
                }
                guard model.allModules.allSatisfy({ !$0.isEnabled }) else {
                    throw InspectionError.failed("Background modules must all be disabled")
                }
                model.showOnboarding = false // in-memory only; no production preference mutation
                showMain()
                if ProcessInfo.processInfo.arguments.contains("--preview-settings-only") {
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "BenchSettings" }) {
                        window.setContentSize(NSSize(width: 520, height: 360))
                    }
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
                        NSApp.appearance = NSAppearance(named: appearance)
                        for section in SettingsSection.primarySections {
                            model.selectSettingsSection(section)
                            try await settle()
                            try capture("settings-" + section.rawValue + "-" + name, directory: directory, observations: &observations)
                        }
                    }
                    let report: [String: Any] = ["settingsOnly": true, "passed": true,
                        "observations": observations, "manualAcceptance": false]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                        .write(to: directory.appendingPathComponent("settings-inspection.json"), options: .atomic)
                    hideMain()
                    NSApp.terminate(nil)
                    return
                }
                try await settle()
                try capture("settings-top", directory: directory, observations: &observations)
                model.selectSettingsSection(.mouse)
                try await settle()
                try capture("settings-mouse-anchor", directory: directory, observations: &observations)
                model.selectSettingsSection(.clipboard)
                try await settle()
                try capture("settings-clipboard-anchor", directory: directory, observations: &observations)
                hideMain()

                model.launchpad.show()
                await model.launchpad.catalogTask?.value
                if let session = model.launchpad.presentation.id {
                    await model.launchpad.prepareIcons(session: session)
                }
                try await settle()
                guard model.launchpad.presentation.phase == .open else {
                    throw InspectionError.failed("Launchpad did not enter open state")
                }
                try capture("launchpad-first-page", directory: directory, observations: &observations,
                            extra: try pageFacts(model.launchpad))
                if model.launchpad.pageCount > 1 {
                    model.launchpad.goToPage(1)
                    if let session = model.launchpad.presentation.id {
                        await model.launchpad.prepareIcons(session: session)
                    }
                    try await settle()
                    try capture("launchpad-second-page", directory: directory, observations: &observations,
                                extra: try pageFacts(model.launchpad))
                }
                if let first = model.launchpad.apps.first {
                    model.launchpad.search = first.name
                    if let session = model.launchpad.presentation.id {
                        await model.launchpad.prepareIcons(session: session)
                    }
                    try await settle()
                    guard model.launchpad.page == 0 else {
                        throw InspectionError.failed("Search failed to reset page")
                    }
                    try capture("launchpad-search", directory: directory, observations: &observations,
                                extra: try pageFacts(model.launchpad))
                }
                guard let main = launchpadWindow(),
                      let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: main.windowNumber, context: nil,
                                                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                    isARepeat: false, keyCode: 53) else {
                    throw InspectionError.failed("No key Launchpad window for local Escape")
                }
                NSApp.postEvent(escape, atStart: false)
                try await settle()
                guard model.launchpad.presentation.phase == .closed else {
                    throw InspectionError.failed("Local Escape did not close Launchpad")
                }
                guard launchpadWindow() == nil, NSMenu.menuBarVisible() == menuBarInitiallyVisible else {
                    throw InspectionError.failed("Escape left the owned window or changed menu visibility")
                }
                observations.append(["check": "local-escape", "passed": true,
                                     "ownedWindowRemoved": true, "menuVisibilityRestored": true])

                model.launchpad.show()
                await model.launchpad.catalogTask?.value
                try await settle()
                guard let reopened = launchpadWindow() else {
                    throw InspectionError.failed("Launchpad reopen has no key window")
                }
                let point = CGPoint(x: 6, y: reopened.frame.height / 2)
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let click = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: reopened.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1) else { continue }
                    NSApp.postEvent(click, atStart: false)
                }
                try await settle()
                guard model.launchpad.presentation.phase == .closed else {
                    throw InspectionError.failed("Local blank click did not close Launchpad")
                }
                guard model.allModules.allSatisfy({ !$0.isEnabled }) else {
                    throw InspectionError.failed("A background module was enabled during inspection")
                }
                guard launchpadWindow() == nil, NSMenu.menuBarVisible() == menuBarInitiallyVisible else {
                    throw InspectionError.failed("Blank click left the owned window or changed menu visibility")
                }
                observations.append(["check": "local-blank-click", "passed": true,
                                     "ownedWindowRemoved": true, "menuVisibilityRestored": true])
                try writeReport(directory: directory, observations: observations, error: nil,
                                enabledModules: model.allModules.filter(\.isEnabled).map { $0.id.rawValue },
                                environment: environment, lifecycleEvents: lifecycle.events)
            } catch {
                observations.append(["failureWindowState": NSApp.windows.map { window in
                    ["number": window.windowNumber, "title": window.title,
                     "frame": NSStringFromRect(window.frame), "visible": window.isVisible,
                     "key": window.isKeyWindow, "canBecomeKey": window.canBecomeKey,
                     "canBecomeMain": window.canBecomeMain, "level": window.level.rawValue,
                     "hasContent": window.contentView != nil] as [String: Any]
                }, "applicationActive": NSApp.isActive,
                   "activationPolicy": NSApp.activationPolicy().rawValue,
                   "mainWindowVisibleModel": model.mainWindowVisible])
                model.launchpad.shutdown()
                try? writeReport(directory: directory, observations: observations, error: error.localizedDescription,
                                 enabledModules: model.allModules.filter(\.isEnabled).map { $0.id.rawValue },
                                environment: environment, lifecycleEvents: lifecycle.events)
            }
            NSApp.terminate(nil)
        }
        return true
    }

    /// Delays exist only in this opt-in smoke runner, to let the actual UI render
    /// after a transition; they are not focus/activation retries in application code.
    private static func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }

    private static func launchpadWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "BenchLaunchpad" }
    }

    private static func inspectionWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, key.isVisible, key.canBecomeKey { return key }
        // macOS may refuse background-initiated activation. Layout can still be
        // inspected in our own visible window; this is NOT evidence of key focus.
        return NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private static func environmentSnapshot() -> PreviewInspectionEnvironment {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return PreviewInspectionEnvironment(screenLocked: session["CGSSessionScreenIsLocked"] as? Bool,
                                            onConsole: session[kCGSessionOnConsoleKey as String] as? Bool,
                                            loginComplete: session[kCGSessionLoginDoneKey as String] as? Bool,
                                            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private static func pageFacts(_ controller: LaunchpadController) throws -> [String: Any] {
        guard let window = launchpadWindow(), let content = window.contentView else {
            throw InspectionError.failed("No owned Launchpad window for measured geometry")
        }
        let layout = LaunchpadLayout(size: content.bounds.size, bottomDockInset: controller.safeArea.bottom,
                                     leftInset: controller.safeArea.left, rightInset: controller.safeArea.right)
        let frames = controller.observedGridFrames
        let expected = controller.apps(on: controller.page).count
        let problems = PreviewGridGeometryEvidence.problems(
            frames: frames, viewport: layout.gridViewportFrame, expectedCount: expected,
            expectedCellSize: CGSize(width: layout.cellWidth, height: layout.cellHeight))
        guard problems.isEmpty else {
            throw InspectionError.failed("measured-grid: " + problems.joined(separator: ", "))
        }
        return ["page": controller.page, "pageCount": controller.pageCount,
                "filteredCount": controller.filteredApps.count, "expectedVisibleCellCount": expected,
                "observedVisibleCellFrames": PreviewGridGeometryEvidence.visibleFrames(frames, in: layout.gridViewportFrame).map(NSStringFromRect),
                "observedAllCellFrameCount": frames.count, "geometryProblems": problems,
                "cachedIcons": controller.iconCache.images.count,
                "requestedRenderPages": controller.pageWindow.indices,
                "phase": String(describing: controller.presentation.phase)]
    }

    private static func capture(_ name: String, directory: URL,
                                observations: inout [[String: Any]], extra: [String: Any] = [:]) throws {
        guard let window = inspectionWindow(), let view = window.contentView else {
            throw InspectionError.failed("No key window while capturing \(name)")
        }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw InspectionError.failed("Cannot allocate own-view bitmap for \(name)")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw InspectionError.failed("Cannot encode own-view bitmap for \(name)")
        }
        try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        var record = extra
        record["capture"] = name
        record["frame"] = NSStringFromRect(window.frame)
        record["contentBounds"] = NSStringFromRect(view.bounds)
        record["windowNumber"] = window.windowNumber
        record["windowIdentifier"] = window.identifier?.rawValue ?? ""
        record["isKey"] = window.isKeyWindow
        record["isVisible"] = window.isVisible
        record["applicationActive"] = NSApp.isActive
        record["pixelWidth"] = rep.pixelsWide
        record["pixelHeight"] = rep.pixelsHigh
        record["method"] = "own NSView cacheDisplay; not desktop/WindowServer capture"
        observations.append(record)
    }

    private static func writeReport(directory: URL, observations: [[String: Any]], error: String?,
                                    enabledModules: [String], environment: PreviewInspectionEnvironment,
                                    lifecycleEvents: [[String: Any]]) throws {
        let focusCaptures = observations.map { record in
            PreviewFocusEvidence.Capture(windowIdentifier: record["windowIdentifier"] as? String ?? "",
                                          applicationActive: record["applicationActive"] as? Bool ?? false,
                                          keyWindow: record["isKey"] as? Bool ?? false)
        }
        let environmentJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(environment))
        var report: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier,
                                     "bundle": Bundle.main.bundleIdentifier ?? "",
                                     "ownViewAndLocalEventsPassed": error == nil,
                                     "fullUIAcceptancePassed": false,
                                     "status": environment.preventsForegroundInspection ? "requires-unlocked-console" : (error == nil ? "own-view-checks-completed" : "failed"),
                                     "observations": observations,
                                     "launchpadForegroundFocusVerified": PreviewFocusEvidence.launchpadVerified(captures: focusCaptures, environment: environment),
                                     "environment": environmentJSON, "lifecycleEvents": lifecycleEvents,
                                     "scope": "own-view measured layout and local dispatch only; human visual/physical-input acceptance still required",
                                     "enabledModules": enabledModules,
                                     "systemInputPosted": false,
                                     "desktopCaptured": false]
        if let error { report["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("inspection.json"), options: .atomic)
    }

    private enum InspectionError: LocalizedError {
        case failed(String)
        var errorDescription: String? { if case .failed(let detail) = self { return detail }; return nil }
    }
}
