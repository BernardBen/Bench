import AppKit
import CoreGraphics

/// Exercises the application's own status menu while inactive. The usual mode
/// is isolated. A separate explicit Preview-only flag tests the normal data and
/// module environment without changing preferences or enabling any modules.
@MainActor
enum PreviewLaunchpadMenuInspection {
    nonisolated static func normalRequestedDirectory(arguments: [String], isPreview: Bool) -> URL? {
        guard arguments.contains("--preview-normal-status-menu-check"),
              !arguments.contains("--preview-ui-check") else { return nil }
        return LaunchpadMenuTraceConfiguration.outputDirectory(isPreview: isPreview, arguments: arguments)
    }

    static var isRequested: Bool {
        let args = ProcessInfo.processInfo.arguments
        return (RuntimeConfiguration.isUIInspection && args.contains("--preview-status-menu-only"))
            || normalRequestedDirectory(arguments: args, isPreview: RuntimeConfiguration.isPreview) != nil
    }

    static func startIfRequested(model: AppModel,
                                 trigger: @escaping (@escaping @MainActor (Bool) -> Void) -> Void) -> Bool {
        let args = ProcessInfo.processInfo.arguments
        let normalDirectory = normalRequestedDirectory(arguments: args, isPreview: RuntimeConfiguration.isPreview)
        let isolatedDirectory = args.contains("--preview-status-menu-only")
            ? PreviewUIInspection.requestedDirectory(arguments: args, isPreview: RuntimeConfiguration.isPreview) : nil
        guard let directory = normalDirectory ?? isolatedDirectory else { return false }
        let normalEnvironment = normalDirectory != nil
        let capturesOwnView = !args.contains("--preview-skip-own-view-capture")
        let expectedWindowLevel = LaunchpadSystemUIPolicy.inspectionWindowLevel(
            arguments: args, isPreview: RuntimeConfiguration.isPreview, isInspection: true)
            ?? LaunchpadSystemUIPolicy.windowLevel
        Task { @MainActor in
            var facts: [[String: Any]] = []
            var failure: String?
            let initialPolicy = NSApp.activationPolicy().rawValue
            func check(_ condition: Bool, _ reason: String) throws {
                if !condition { throw inspectionError(reason) }
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if !normalEnvironment {
                    try check(model.allModules.allSatisfy { !$0.isEnabled }, "background modules enabled")
                }
                facts.append(["step": "runtime-mode", "normalEnvironment": normalEnvironment,
                              "dataDirectoryName": RuntimeConfiguration.dataDirectoryName,
                              "capturesOwnView": capturesOwnView,
                              "enabledModules": model.allModules.filter { $0.isEnabled }.map { $0.id.rawValue }])
                try await Task.sleep(for: .seconds(1))
                for iteration in 1...2 {
                    let environment = environmentSnapshot()
                    facts.append(["step": "environment", "iteration": iteration,
                                  "screenLocked": environment.screenLocked as Any? ?? NSNull(),
                                  "onConsole": environment.onConsole as Any? ?? NSNull(),
                                  "loginComplete": environment.loginComplete as Any? ?? NSNull(),
                                  "frontmostBundle": environment.frontmostBundleIdentifier as Any? ?? NSNull()])
                    try check(!environment.preventsForegroundInspection, "requires-unlocked-console: no foreground inspection attempted")
                    try check(!NSApp.isActive, "status menu must start inactive")
                    // Compare cleanup with this opening's foreground/options, not a
                    // snapshot from before the preceding inspection cycle.
                    let originalForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    let originalOptions = NSApp.presentationOptions.rawValue
                    facts.append(["step": "before-menu", "iteration": iteration, "active": NSApp.isActive,
                                  "foregroundPID": originalForeground as Any? ?? NSNull(),
                                  "uptime": ProcessInfo.processInfo.systemUptime])
                    var dispatched: Bool?
                    trigger { dispatched = $0 }
                    try await waitUntil(timeout: 3, reason: "menu-no-dispatch: own menu action was not acknowledged") {
                        dispatched != nil
                    }
                    try check(dispatched == true, "menu-no-dispatch: own menu action was not acknowledged")
                    facts.append(["step": "menu-action-acknowledged", "iteration": iteration,
                                  "uptime": ProcessInfo.processInfo.systemUptime])
                    LaunchpadMenuTrace.record("inspection.action", fields: ["iteration": String(iteration)])
                    var observedSession: UUID?
                    try await waitUntil(timeout: 9, reason: "activation-timeout: no active/key open session after acknowledged menu action") {
                        if let id = model.launchpad.presentation.id { observedSession = id }
                        else if observedSession != nil { throw inspectionError("session-dismissed-before-ready") }
                        return model.launchpad.presentation.phase == .open && NSApp.isActive && ownedWindow()?.isKeyWindow == true
                    }
                    guard let session = model.launchpad.presentation.id else { throw inspectionError("session-dismissed-before-ready") }
                    LaunchpadMenuTrace.record("inspection.ready", session: session, fields: ["iteration": String(iteration)])
                    // Optional automation isolation: only this own window's mouse
                    // traffic is ignored during noninteractive geometry checks.
                    // Keyboard/Escape, app deactivation and Space changes remain live.
                    let mouseIsolation = args.contains("--preview-isolate-own-mouse")
                        ? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel]) { event in
                            guard event.window?.identifier?.rawValue == "BenchLaunchpad" else { return event }
                            LaunchpadMenuTrace.record("inspection.ignoredMouse", session: session,
                                                      fields: ["type": String(describing: event.type)])
                            return nil
                        } : nil
                    defer { if let mouseIsolation { NSEvent.removeMonitor(mouseIsolation) } }
                    let ready = try await waitForGeometry(model.launchpad, session: session, page: 0, query: "")
                    guard let window = ownedWindow() else { throw inspectionError("owned window missing") }
                    try check(NSScreen.screens.contains { $0.frame == window.frame }, "not screen-sized")
                    try check(window.collectionBehavior == [.managed], "unexpected Space behavior")
                    try check(window.level == expectedWindowLevel, "unexpected overlay level")
                    try check(NSApp.presentationOptions == LaunchpadSystemUIPolicy.presentationOptions, "system UI options mismatch")
                    // A request bit alone is not a stable presentation observation.
                    // These inspect AppKit state, not per-display screen pixels.
                    for delay in [0.25, 0.75] {
                        try await Task.sleep(for: .seconds(delay))
                        try check(model.launchpad.presentation.id == session && window.isKeyWindow && NSApp.isActive,
                                  "overlay lost active/key during system UI observation")
                        try check(NSApp.currentSystemPresentationOptions == LaunchpadSystemUIPolicy.presentationOptions,
                                  "effective system UI options mismatch")
                        try check(!NSMenu.menuBarVisible(), "menu bar remains selectable")
                        facts.append(["step": "system-ui-observation", "iteration": iteration,
                                      "active": NSApp.isActive, "key": window.isKeyWindow,
                                      "main": window.isMainWindow,
                                      "requestedOptions": NSApp.presentationOptions.rawValue,
                                      "effectiveOptions": NSApp.currentSystemPresentationOptions.rawValue,
                                      "menuBarVisible": NSMenu.menuBarVisible(),
                                      "uptime": ProcessInfo.processInfo.systemUptime])
                    }
                    try check(NSApp.activationPolicy().rawValue == initialPolicy, "Dock policy changed")
                    facts.append(["step": "overlay-open", "iteration": iteration, "frame": NSStringFromRect(window.frame),
                                  "active": NSApp.isActive, "key": window.isKeyWindow,
                                  "windowLevel": window.level.rawValue,
                                  "options": NSApp.presentationOptions.rawValue, "policy": NSApp.activationPolicy().rawValue,
                                  "pageCount": model.launchpad.pageCount, "gridCount": model.launchpad.observedGridFrames.count,
                                  "geometry": ready, "uptime": ProcessInfo.processInfo.systemUptime])
                    if iteration == 1 {
                        if capturesOwnView { try capture(window, to: directory.appendingPathComponent("overlay-own-view.png")) }
                        for page in [1, 0, min(2, model.launchpad.pageCount - 1), 0] where page < model.launchpad.pageCount {
                            model.launchpad.goToPage(page)
                            let geometry = try await waitForGeometry(model.launchpad, session: session, page: page, query: "")
                            facts.append(["step": "page-check", "target": page, "actual": model.launchpad.page,
                                          "phase": String(describing: model.launchpad.presentation.phase),
                                          "gridCount": model.launchpad.observedGridFrames.count, "geometry": geometry])
                        }
                        guard let searchApp = model.launchpad.apps.first(where: { !$0.name.isEmpty }) else {
                            throw inspectionError("catalog has no app for search inspection")
                        }
                        let query = searchApp.name
                        model.launchpad.search = query
                        let search = try await waitForGeometry(model.launchpad, session: session, page: 0, query: query)
                        try check(model.launchpad.filteredApps.contains { $0.id == searchApp.id }, "catalog-backed search result missing")
                        facts.append(["step": "search-check", "query": query, "expectedAppID": searchApp.id, "geometry": search])
                        if capturesOwnView { try capture(window, to: directory.appendingPathComponent("overlay-search-own-view.png")) }
                        model.launchpad.search = ""
                        let restored = try await waitForGeometry(model.launchpad, session: session, page: 0, query: "")
                        facts.append(["step": "paging-search-passed", "geometry": restored])
                    }
                    try check(model.launchpad.presentation.id == session && model.launchpad.presentation.phase == .open,
                              "session-dismissed-before-escape")
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                       isARepeat: false, keyCode: 53) else {
                        throw inspectionError("synthetic Escape construction failed")
                    }
                    facts.append(["step": "escape-posted", "iteration": iteration, "session": session.uuidString,
                                  "uptime": ProcessInfo.processInfo.systemUptime])
                    LaunchpadMenuTrace.record("inspection.escape", session: session, fields: ["iteration": String(iteration)])
                    NSApp.postEvent(event, atStart: false)
                    try await waitUntil(timeout: 3, reason: "Escape cleanup or foreground restoration timed out") {
                        model.launchpad.presentation.phase == .closed && ownedWindow() == nil
                            && NSApp.presentationOptions.rawValue == originalOptions
                            && NSWorkspace.shared.frontmostApplication?.processIdentifier == originalForeground
                    }
                    try check(model.launchpad.presentation.phase == .closed, "Escape did not close")
                    try check(ownedWindow() == nil, "overlay residue")
                    try check(NSApp.presentationOptions.rawValue == originalOptions, "presentation options not restored")
                    try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == originalForeground, "previous foreground not restored")
                    facts.append(["step": "escape-cleanup-passed", "iteration": iteration])
                }
            } catch {
                failure = error.localizedDescription
                facts.append(["step": "failure-state", "phase": String(describing: model.launchpad.presentation.phase),
                              "page": model.launchpad.page, "search": model.launchpad.search,
                              "transitioning": model.launchpad.isPageTransitioning, "geometry": geometryFacts(model.launchpad),
                              "uptime": ProcessInfo.processInfo.systemUptime])
                LaunchpadMenuTrace.record("inspection.failure", session: model.launchpad.presentation.id,
                                          fields: ["reason": error.localizedDescription])
            }
            model.launchpad.shutdown()
            var report: [String: Any] = ["passed": failure == nil, "facts": facts,
                                         "bundle": Bundle.main.bundleURL.path,
                                         "build": Bundle.main.infoDictionary?["CFBundleVersion"] ?? "unknown",
                                         "pid": ProcessInfo.processInfo.processIdentifier,
                                         "initialPolicy": initialPolicy,
                                         "normalEnvironment": normalEnvironment,
                                         "visualPixelsVerified": false]
            if let failure { report["failure"] = failure }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                // Keep every attempt as well as the conventional latest report.
                let name = "status-menu-inspection-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).json"
                try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
                try? data.write(to: directory.appendingPathComponent("status-menu-inspection.json"), options: .atomic)
            }
            NSApp.terminate(nil)
        }
        return true
    }

    nonisolated private static func inspectionError(_ reason: String) -> NSError {
        NSError(domain: "PreviewLaunchpadMenuInspection", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
    }

    private static func waitUntil(timeout: TimeInterval, reason: String, condition: () throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw inspectionError(reason)
    }

    private static func ownedWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "BenchLaunchpad" && $0.isVisible }
    }

    private static func environmentSnapshot() -> PreviewInspectionEnvironment {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return PreviewInspectionEnvironment(screenLocked: session["CGSSessionScreenIsLocked"] as? Bool,
                                            onConsole: session[kCGSessionOnConsoleKey as String] as? Bool,
                                            loginComplete: session[kCGSessionLoginDoneKey as String] as? Bool,
                                            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private static func geometryFacts(_ controller: LaunchpadController) -> [String: Any] {
        guard let window = ownedWindow(), let content = window.contentView else { return ["problems": ["owned-window-missing"]] }
        let layout = LaunchpadLayout(size: content.bounds.size, bottomDockInset: controller.safeArea.bottom,
                                    leftInset: controller.safeArea.left, rightInset: controller.safeArea.right)
        let frames = controller.observedGridFrames
        let visible = PreviewGridGeometryEvidence.visibleFrames(frames, in: layout.gridViewportFrame)
        let expected = controller.apps(on: controller.page).count
        let problems = PreviewGridGeometryEvidence.problems(frames: frames, viewport: layout.gridViewportFrame,
                                                             expectedCount: expected,
                                                             expectedCellSize: CGSize(width: layout.cellWidth, height: layout.cellHeight))
        return ["page": controller.page, "filteredCount": controller.filteredApps.count,
                "expectedVisibleCellCount": expected, "visibleCellCount": visible.count,
                "visibleFrames": visible.map(NSStringFromRect), "problems": problems,
                "windowLevel": window.level.rawValue, "windowOcclusionState": window.occlusionState.rawValue,
                "windowKey": window.isKeyWindow, "windowMain": window.isMainWindow,
                "contentNeedsLayout": content.needsLayout, "contentNeedsDisplay": content.needsDisplay,
                "renderedModelPages": controller.renderedPages.map { ["index": $0.index, "appCount": $0.apps.count] },
                "renderedModelAppIDs": controller.renderedPages.flatMap { $0.apps.map(\.id) }]
    }

    private static func waitForGeometry(_ controller: LaunchpadController, session: UUID,
                                        page: Int, query: String) async throws -> [String: Any] {
        var stableSamples = 0
        var previousFrames: [String] = []
        var last: [String: Any] = [:]
        do {
            try await waitUntil(timeout: 9, reason: "geometry-timeout") {
                guard controller.presentation.id == session, controller.presentation.phase == .open else {
                    throw inspectionError("session-dismissed-before-escape")
                }
                ownedWindow()?.contentView?.layoutSubtreeIfNeeded()
                last = geometryFacts(controller)
                let frames = last["visibleFrames"] as? [String] ?? []
                let ready = NSApp.isActive && ownedWindow()?.isKeyWindow == true
                    && controller.catalogTask == nil && !controller.isPageTransitioning
                    && controller.iconCache.hasIcons(for: controller.apps(on: page))
                    && controller.page == page && controller.search == query
                    && (last["problems"] as? [String])?.isEmpty == true
                stableSamples = ready ? (frames == previousFrames ? stableSamples + 1 : 1) : 0
                previousFrames = frames
                return stableSamples >= 3
            }
        } catch {
            throw inspectionError("\(error.localizedDescription); targetPage=\(page); query=\(query); geometry=\(last)")
        }
        return last
    }

    private static func capture(_ window: NSWindow, to url: URL) throws {
        guard let view = window.contentView else { throw inspectionError("own-view capture missing content") }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw inspectionError("own-view capture bitmap allocation failed")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw inspectionError("own-view capture PNG encoding failed")
        }
        try png.write(to: url, options: .atomic)
    }
}
