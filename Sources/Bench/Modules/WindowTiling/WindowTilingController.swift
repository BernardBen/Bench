import Foundation
import AppKit
import ApplicationServices

struct AXWindowKey: Hashable {
    let element: AXUIElement

    static func == (lhs: AXWindowKey, rhs: AXWindowKey) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

@MainActor
final class WindowTilingController {
    struct OpenWindowCandidate: Identifiable {
        let id: AXWindowKey
        let pid: pid_t
        let appName: String
        let windowTitle: String
        let appIcon: NSImage?
        let axElement: AXUIElement
        let appElement: AXUIElement
        let currentAXRect: CGRect
    }

    enum WindowSplitOutcome: Equatable {
        case applied(preset: WindowSplitPreset, appNames: [String])
        case needsAccessibility
        case noSelection
        case failed
    }

    enum WindowSplitRestoreOutcome: Equatable {
        case restored(appNames: [String])
        case needsAccessibility
        case nothingToRestore
        case failed
    }

    enum WindowSplitReflowOutcome: Equatable {
        case downgradedToLeftRight(appNames: [String], removedNames: [String])
        case exitedRestored(appName: String)
        case exitedEmpty
    }

    private enum AXApplyResult {
        case applied(CGRect)
        case apiDisabled
        case failed
    }

    private enum WindowValidation {
        case valid
        case fullScreen
        case unsupported
    }

    private var groupState = WindowSplitGroupState<AXWindowKey>()
    private var trackedCandidates: [AXWindowKey: OpenWindowCandidate] = [:]
    private var activeScreenFrame: CGRect?
    private var isApplyingLayout = false
    private let watcher = WindowSplitWatcher()

    private var gapProvider: () -> WindowTilingGap = { .none }

    var onAutomaticReflow: ((WindowSplitReflowOutcome) -> Void)?

    var activeSplitPreset: WindowSplitPreset? { groupState.preset }
    var activeSplitMembers: [WindowSplitGroupMember<AXWindowKey>] { groupState.activeMembers }
    var restorableCount: Int { groupState.restorableCount }

    init() {
        watcher.onDirty = { [weak self] in
            self?.checkTrackedWindowsLiveness()
        }
    }

    func configureAutoReflowContext(gapProvider: @escaping () -> WindowTilingGap) {
        self.gapProvider = gapProvider
    }

    func stopWatching() {
        watcher.stop()
    }

    // MARK: - Window enumeration & split apply

    func enumerateOpenWindows() -> [OpenWindowCandidate] {
        guard AXIsProcessTrusted() else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier

        var orderedPIDs: [pid_t] = []
        var seenPIDs = Set<pid_t>()

        let cgList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in cgList {
            let layer = entry[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            guard let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            guard pid != ownPID, seenPIDs.insert(pid).inserted else { continue }
            if let bounds = entry[kCGWindowBounds as String] as? [String: Any] {
                let width = (bounds["Width"] as? NSNumber)?.doubleValue ?? 0
                let height = (bounds["Height"] as? NSNumber)?.doubleValue ?? 0
                guard width >= 100, height >= 80 else { continue }
            }
            orderedPIDs.append(pid)
        }

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid != ownPID,
                  app.activationPolicy == .regular,
                  !app.isHidden,
                  seenPIDs.insert(pid).inserted else { continue }
            orderedPIDs.append(pid)
        }

        var candidates: [OpenWindowCandidate] = []
        var seenWindows = Set<AXWindowKey>()

        for pid in orderedPIDs {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular,
                  !app.isHidden,
                  !app.isTerminated else { continue }

            let appName = app.localizedName ?? "未知应用"
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.4)

            let axWindows = copyAXElementArray(appElement, attribute: kAXWindowsAttribute as CFString)
            let icon = app.icon

            for window in axWindows {
                if copyBool(window, attribute: kAXMinimizedAttribute as CFString) == true {
                    continue
                }
                guard validateWindow(window) == .valid,
                      let rect = readAXFrame(of: window),
                      rect.width >= 100,
                      rect.height >= 80 else {
                    continue
                }
                let key = AXWindowKey(element: window)
                guard seenWindows.insert(key).inserted else { continue }

                let rawTitle = (copyString(window, attribute: kAXTitleAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty ? appName : rawTitle

                candidates.append(OpenWindowCandidate(
                    id: key,
                    pid: pid,
                    appName: appName,
                    windowTitle: title,
                    appIcon: icon,
                    axElement: window,
                    appElement: appElement,
                    currentAXRect: rect
                ))
            }
        }

        return candidates
    }

    func applySplitLayout(
        preset: WindowSplitPreset,
        selections: [OpenWindowCandidate?],
        gap: WindowTilingGap,
        targetScreen: NSScreen?
    ) -> WindowSplitOutcome {
        guard AXIsProcessTrusted() else { return .needsAccessibility }
        let chosenCount = selections.compactMap { $0 }.count
        guard chosenCount > 0 else { return .noSelection }

        let nsScreens = NSScreen.screens
        guard let primaryHeight = nsScreens.first?.frame.height,
              let screenObj = targetScreen ?? NSScreen.main ?? nsScreens.first else {
            return .failed
        }
        let tilingScreen = WindowTilingScreen(frame: screenObj.frame, visibleFrame: screenObj.visibleFrame)
        let slotRects = WindowSplitLayout.slotAXRects(
            for: preset,
            in: tilingScreen,
            primaryScreenHeight: primaryHeight,
            gap: gap.cgFloat
        )
        let boundedArea = WindowSplitLayout.fullWorkAreaAXRect(
            in: tilingScreen,
            primaryScreenHeight: primaryHeight,
            gap: gap.cgFloat
        )

        isApplyingLayout = true
        defer { isApplyingLayout = false }

        var appliedNames: [String] = []
        var appliedMembers: [WindowSplitGroupMember<AXWindowKey>] = []
        var nextTracked = trackedCandidates
        var sawAPIDisabled = false

        for (index, candidate) in selections.enumerated() {
            guard let candidate, index < slotRects.count else { continue }
            AXUIElementSetMessagingTimeout(candidate.appElement, 1.0)
            AXUIElementSetMessagingTimeout(candidate.axElement, 1.0)
            let originalRect = readAXFrame(of: candidate.axElement) ?? candidate.currentAXRect
            let sizeSettable = isAttributeSettable(candidate.axElement, attribute: kAXSizeAttribute as CFString)

            switch applyAXFrame(
                slotRects[index],
                originalRect: originalRect,
                to: candidate.axElement,
                appElement: candidate.appElement,
                applySize: sizeSettable,
                workArea: boundedArea
            ) {
            case .applied:
                let member = WindowSplitGroupMember(
                    id: candidate.id,
                    appName: candidate.appName,
                    windowTitle: candidate.windowTitle,
                    originalAXRect: originalRect
                )
                appliedMembers.append(member)
                appliedNames.append(candidate.appName)
                nextTracked[candidate.id] = candidate
                AXUIElementPerformAction(candidate.axElement, kAXRaiseAction as CFString)
                NSRunningApplication(processIdentifier: candidate.pid)?.activate(options: [])

            case .apiDisabled:
                sawAPIDisabled = true

            case .failed:
                break
            }
        }

        if appliedNames.isEmpty {
            return sawAPIDisabled ? .needsAccessibility : .failed
        }

        activeScreenFrame = screenObj.frame
        groupState.recordApplied(preset: preset, members: appliedMembers)
        trackedCandidates = nextTracked
        pruneTrackedCandidates()
        armWatcherForActiveMembers()
        return .applied(preset: preset, appNames: appliedNames)
    }

    // MARK: - Group restore & dynamic 3->2 reflow

    func restoreLastSplit() -> WindowSplitRestoreOutcome {
        guard AXIsProcessTrusted() else { return .needsAccessibility }
        guard groupState.restorableCount > 0 else { return .nothingToRestore }

        watcher.stop()
        isApplyingLayout = true
        defer { isApplyingLayout = false }

        let members = groupState.popRestoreAll()
        var restoredNames: [String] = []
        var sawAPIDisabled = false

        for member in members {
            guard let candidate = trackedCandidates[member.id],
                  let app = NSRunningApplication(processIdentifier: candidate.pid),
                  !app.isTerminated,
                  let currentRect = readAXFrame(of: candidate.axElement) else {
                continue
            }
            AXUIElementSetMessagingTimeout(candidate.appElement, 1.0)
            AXUIElementSetMessagingTimeout(candidate.axElement, 1.0)
            let sizeSettable = isAttributeSettable(candidate.axElement, attribute: kAXSizeAttribute as CFString)

            switch applyAXFrame(
                member.originalAXRect,
                originalRect: currentRect,
                to: candidate.axElement,
                appElement: candidate.appElement,
                applySize: sizeSettable,
                workArea: nil
            ) {
            case .applied:
                restoredNames.append(member.appName)
            case .apiDisabled:
                sawAPIDisabled = true
            case .failed:
                break
            }
        }

        trackedCandidates.removeAll()
        activeScreenFrame = nil

        if restoredNames.isEmpty {
            return sawAPIDisabled ? .needsAccessibility : .failed
        }
        return .restored(appNames: restoredNames)
    }

    func removeFromActiveSplit(
        _ windowID: AXWindowKey,
        gap: WindowTilingGap
    ) -> WindowSplitReflowOutcome? {
        guard AXIsProcessTrusted() else { return nil }
        return processRemovals(
            [windowID],
            explicitRemoval: true,
            gap: gap
        )
    }

    private func checkTrackedWindowsLiveness() {
        guard !isApplyingLayout, groupState.isActive, AXIsProcessTrusted() else { return }

        var windowsByPID: [pid_t: [AXUIElement]?] = [:]
        var deadIDs = Set<AXWindowKey>()

        for member in groupState.activeMembers {
            guard let candidate = trackedCandidates[member.id] else {
                deadIDs.insert(member.id)
                continue
            }
            guard let app = NSRunningApplication(processIdentifier: candidate.pid),
                  !app.isTerminated,
                  !app.isHidden else {
                deadIDs.insert(member.id)
                continue
            }
            if copyBool(candidate.axElement, attribute: kAXMinimizedAttribute as CFString) == true {
                deadIDs.insert(member.id)
                continue
            }
            if readAXFrame(of: candidate.axElement) == nil {
                deadIDs.insert(member.id)
                continue
            }

            let windowList: [AXUIElement]?
            if let cached = windowsByPID[candidate.pid] {
                windowList = cached
            } else {
                AXUIElementSetMessagingTimeout(candidate.appElement, 0.35)
                let fetched = copyAXWindowListIfReadable(candidate.appElement)
                windowsByPID[candidate.pid] = fetched
                windowList = fetched
            }

            if let windowList, !windowList.contains(where: { CFEqual($0, candidate.axElement) }) {
                deadIDs.insert(member.id)
            }
        }

        guard !deadIDs.isEmpty else { return }
        if let outcome = processRemovals(
            deadIDs,
            explicitRemoval: false,
            gap: gapProvider()
        ) {
            onAutomaticReflow?(outcome)
        }
    }

    private func processRemovals(
        _ removedIDs: Set<AXWindowKey>,
        explicitRemoval: Bool,
        gap: WindowTilingGap
    ) -> WindowSplitReflowOutcome? {
        guard !isApplyingLayout else { return nil }
        isApplyingLayout = true
        defer { isApplyingLayout = false }

        let plan = groupState.handleMembersRemoved(
            removedIDs,
            explicitRemoval: explicitRemoval
        )

        switch plan {
        case .ignore:
            return nil

        case .downgradeToLeftRight(let remaining, let restoredRemoved):
            restoreMembersIfAlive(restoredRemoved)
            let appNames = applyLeftRightToRemaining(remaining, gap: gap)
            pruneTrackedCandidates()
            armWatcherForActiveMembers()
            return .downgradedToLeftRight(
                appNames: appNames.isEmpty ? remaining.map(\.appName) : appNames,
                removedNames: restoredRemoved.map(\.appName)
            )

        case .exitRestoreRemaining(let remaining, let restoredRemoved):
            watcher.stop()
            restoreMembersIfAlive(restoredRemoved)
            restoreMembersIfAlive([remaining])
            trackedCandidates.removeAll()
            activeScreenFrame = nil
            return .exitedRestored(appName: remaining.appName)

        case .exitEmpty(let restoredRemoved):
            watcher.stop()
            restoreMembersIfAlive(restoredRemoved)
            trackedCandidates.removeAll()
            activeScreenFrame = nil
            return .exitedEmpty
        }
    }

    private func restoreMembersIfAlive(_ members: [WindowSplitGroupMember<AXWindowKey>]) {
        for member in members {
            guard let candidate = trackedCandidates[member.id],
                  let app = NSRunningApplication(processIdentifier: candidate.pid),
                  !app.isTerminated,
                  let currentRect = readAXFrame(of: candidate.axElement) else {
                continue
            }
            AXUIElementSetMessagingTimeout(candidate.appElement, 1.0)
            AXUIElementSetMessagingTimeout(candidate.axElement, 1.0)
            let sizeSettable = isAttributeSettable(candidate.axElement, attribute: kAXSizeAttribute as CFString)
            _ = applyAXFrame(
                member.originalAXRect,
                originalRect: currentRect,
                to: candidate.axElement,
                appElement: candidate.appElement,
                applySize: sizeSettable,
                workArea: nil
            )
        }
    }

    private func applyLeftRightToRemaining(
        _ remaining: [WindowSplitGroupMember<AXWindowKey>],
        gap: WindowTilingGap
    ) -> [String] {
        guard let screen = resolveScreen(for: remaining),
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return []
        }
        let slotRects = WindowSplitLayout.slotAXRects(
            for: .leftRight,
            in: screen,
            primaryScreenHeight: primaryHeight,
            gap: gap.cgFloat
        )
        let boundedArea = WindowSplitLayout.fullWorkAreaAXRect(
            in: screen,
            primaryScreenHeight: primaryHeight,
            gap: gap.cgFloat
        )

        var appliedNames: [String] = []
        for (index, member) in remaining.enumerated() where index < slotRects.count {
            guard let candidate = trackedCandidates[member.id],
                  let app = NSRunningApplication(processIdentifier: candidate.pid),
                  !app.isTerminated else {
                continue
            }
            AXUIElementSetMessagingTimeout(candidate.appElement, 1.0)
            AXUIElementSetMessagingTimeout(candidate.axElement, 1.0)
            let currentRect = readAXFrame(of: candidate.axElement) ?? candidate.currentAXRect
            let sizeSettable = isAttributeSettable(candidate.axElement, attribute: kAXSizeAttribute as CFString)

            if case .applied = applyAXFrame(
                slotRects[index],
                originalRect: currentRect,
                to: candidate.axElement,
                appElement: candidate.appElement,
                applySize: sizeSettable,
                workArea: boundedArea
            ) {
                AXUIElementPerformAction(candidate.axElement, kAXRaiseAction as CFString)
                app.activate(options: [])
                appliedNames.append(member.appName)
            }
        }
        return appliedNames
    }

    private func resolveScreen(for members: [WindowSplitGroupMember<AXWindowKey>]) -> WindowTilingScreen? {
        let nsScreens = NSScreen.screens
        guard let primaryHeight = nsScreens.first?.frame.height else { return nil }
        let screens = nsScreens.map { WindowTilingScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }

        if let activeScreenFrame,
           let matched = screens.first(where: { WindowTilingLayout.approxEqual($0.frame, activeScreenFrame, tolerance: 8) }) {
            return matched
        }
        if let firstID = members.first?.id,
           let candidate = trackedCandidates[firstID],
           let rect = readAXFrame(of: candidate.axElement),
           let screen = WindowTilingLayout.screen(containingAXRect: rect, screens: screens, primaryScreenHeight: primaryHeight) {
            return screen
        }
        if let main = NSScreen.main {
            return WindowTilingScreen(frame: main.frame, visibleFrame: main.visibleFrame)
        }
        return screens.first
    }

    private func armWatcherForActiveMembers() {
        guard groupState.isActive else {
            watcher.stop()
            return
        }
        let activeCandidates = groupState.activeMembers.compactMap { trackedCandidates[$0.id] }
        watcher.watch(candidates: activeCandidates)
    }

    private func pruneTrackedCandidates() {
        let retainedIDs = Set(groupState.restoreArchive.keys)
        trackedCandidates = trackedCandidates.filter { retainedIDs.contains($0.key) }
    }

    // MARK: - AX helpers

    private func validateWindow(_ window: AXUIElement) -> WindowValidation {
        if let role = copyString(window, attribute: kAXRoleAttribute as CFString),
           role != (kAXWindowRole as String) {
            return .unsupported
        }
        if copyBool(window, attribute: "AXFullScreen" as CFString) == true {
            return .fullScreen
        }
        let subrole = copyString(window, attribute: kAXSubroleAttribute as CFString)
        guard WindowTilingLayout.supportsSubrole(subrole) else {
            return .unsupported
        }
        guard isAttributeSettable(window, attribute: kAXPositionAttribute as CFString) else {
            return .unsupported
        }
        guard let rect = readAXFrame(of: window), rect.width >= 40, rect.height >= 40 else {
            return .unsupported
        }
        return .valid
    }

    private func applyAXFrame(
        _ rect: CGRect,
        originalRect: CGRect,
        to window: AXUIElement,
        appElement: AXUIElement,
        applySize: Bool,
        workArea: CGRect?
    ) -> AXApplyResult {
        let enhancedAttr = "AXEnhancedUserInterface" as CFString
        let wasEnhanced = copyBool(appElement, attribute: enhancedAttr) == true
        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced {
                AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
            }
        }

        var anySuccess = false
        var sawAPIDisabled = false

        func setAttr(_ attribute: CFString, _ value: CFTypeRef) {
            let err = AXUIElementSetAttributeValue(window, attribute, value)
            if err == .success {
                anySuccess = true
            } else if err == .apiDisabled {
                sawAPIDisabled = true
            }
        }

        var origin = rect.origin
        var size = rect.size

        if applySize, let sizeValue = AXValueCreate(.cgSize, &size) {
            setAttr(kAXSizeAttribute as CFString, sizeValue)
            if sawAPIDisabled { return .apiDisabled }
        }
        if let posValue = AXValueCreate(.cgPoint, &origin) {
            setAttr(kAXPositionAttribute as CFString, posValue)
            if sawAPIDisabled { return .apiDisabled }
        }
        if applySize, let sizeValue = AXValueCreate(.cgSize, &size) {
            setAttr(kAXSizeAttribute as CFString, sizeValue)
            if sawAPIDisabled { return .apiDisabled }
        }

        var finalRect = readAXFrame(of: window)

        if applySize, let readBack = finalRect,
           abs(readBack.width - rect.width) > 2 || abs(readBack.height - rect.height) > 2,
           let sizeValue = AXValueCreate(.cgSize, &size) {
            setAttr(kAXSizeAttribute as CFString, sizeValue)
            if sawAPIDisabled { return .apiDisabled }
            finalRect = readAXFrame(of: window) ?? finalRect
        }

        // If an app enforced a larger minimum size and overflowed workArea, pull its origin back inside.
        if let workArea, let readBack = finalRect,
           !WindowTilingLayout.approxEqual(readBack, rect, tolerance: 2) {
            let clampedX = min(max(rect.origin.x, workArea.minX), max(workArea.minX, workArea.maxX - readBack.width))
            let clampedY = min(max(rect.origin.y, workArea.minY), max(workArea.minY, workArea.maxY - readBack.height))
            var clampedOrigin = CGPoint(x: Foundation.round(clampedX), y: Foundation.round(clampedY))
            if clampedOrigin != readBack.origin,
               let clampedPos = AXValueCreate(.cgPoint, &clampedOrigin) {
                setAttr(kAXPositionAttribute as CFString, clampedPos)
                if sawAPIDisabled { return .apiDisabled }
                finalRect = readAXFrame(of: window) ?? finalRect
            }
        }

        let resolvedRect = finalRect ?? rect
        let matchedTarget = finalRect.map { WindowTilingLayout.approxEqual($0, rect, tolerance: 24) } ?? false
        let changedOriginal = finalRect.map { !WindowTilingLayout.approxEqual($0, originalRect, tolerance: 1) } ?? false
        if anySuccess || matchedTarget || changedOriginal {
            return .applied(resolvedRect)
        }
        return .failed
    }

    private func readAXFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        let posAX = unsafeBitCast(posRef, to: AXValue.self)
        let sizeAX = unsafeBitCast(sizeRef, to: AXValue.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posAX, .cgPoint, &origin),
              AXValueGetValue(sizeAX, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private func copyAXWindowListIfReadable(_ appElement: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AnyObject] else {
            return nil
        }
        return list.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeBitCast(item, to: AXUIElement.self) : nil
        }
    }

    private func copyAXElementArray(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        copyAXWindowListIfReadable(element) ?? []
    }

    private func copyString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private func copyBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let number = value as? NSNumber else { return nil }
        return number.boolValue
    }

    private func isAttributeSettable(_ element: AXUIElement, attribute: CFString) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return err == .success && settable.boolValue
    }
}

// MARK: - Window liveness watcher

@MainActor
private final class WindowSplitWatcher {
    private final class ObserverContext: @unchecked Sendable {
        weak var owner: WindowSplitWatcher?
        init(owner: WindowSplitWatcher) { self.owner = owner }
    }

    private struct RegistrationRecord {
        let observer: AXObserver
        let items: [(AXUIElement, CFString)]
    }

    var onDirty: (() -> Void)?

    private var registrations: [RegistrationRecord] = []
    private var contextRef: Unmanaged<ObserverContext>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pendingWorkItem: DispatchWorkItem?

    func watch(candidates: [WindowTilingController.OpenWindowCandidate]) {
        stop()
        guard !candidates.isEmpty, AXIsProcessTrusted() else { return }

        let context = ObserverContext(owner: self)
        let retainedContext = Unmanaged.passRetained(context)
        contextRef = retainedContext
        let refcon = retainedContext.toOpaque()

        var byPID: [pid_t: [WindowTilingController.OpenWindowCandidate]] = [:]
        for candidate in candidates {
            byPID[candidate.pid, default: []].append(candidate)
        }

        for (pid, appCandidates) in byPID {
            var observer: AXObserver?
            let err = AXObserverCreate(pid, { _, _, _, rawContext in
                guard let rawContext else { return }
                let ctx = Unmanaged<ObserverContext>.fromOpaque(rawContext).takeUnretainedValue()
                Task { @MainActor in
                    ctx.owner?.scheduleCheck()
                }
            }, &observer)
            guard err == .success, let observer else { continue }

            var items: [(AXUIElement, CFString)] = []
            if let appElement = appCandidates.first?.appElement {
                for note in [kAXFocusedWindowChangedNotification as CFString, kAXMainWindowChangedNotification as CFString] {
                    if AXObserverAddNotification(observer, appElement, note, refcon) == .success {
                        items.append((appElement, note))
                    }
                }
            }
            for candidate in appCandidates {
                for note in [kAXUIElementDestroyedNotification as CFString, kAXWindowMiniaturizedNotification as CFString] {
                    if AXObserverAddNotification(observer, candidate.axElement, note, refcon) == .success {
                        items.append((candidate.axElement, note))
                    }
                }
            }

            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            registrations.append(RegistrationRecord(observer: observer, items: items))
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let observedNames: [NSNotification.Name] = [
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        for name in observedNames {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleCheck()
                }
            }
            workspaceObservers.append(token)
        }
    }

    func stop() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil

        for record in registrations {
            for (element, note) in record.items {
                AXObserverRemoveNotification(record.observer, element, note)
            }
            let source = AXObserverGetRunLoopSource(record.observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        registrations.removeAll()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()

        if let contextRef {
            contextRef.takeUnretainedValue().owner = nil
            contextRef.release()
            self.contextRef = nil
        }
    }

    private func scheduleCheck() {
        pendingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingWorkItem = nil
            self?.onDirty?()
        }
        pendingWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: item)
    }

    deinit {
        pendingWorkItem?.cancel()
        for record in registrations {
            for (element, note) in record.items {
                AXObserverRemoveNotification(record.observer, element, note)
            }
            let source = AXObserverGetRunLoopSource(record.observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        if let contextRef {
            contextRef.takeUnretainedValue().owner = nil
            contextRef.release()
        }
    }
}
