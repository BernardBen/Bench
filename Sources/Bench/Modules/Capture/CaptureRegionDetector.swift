import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Snap candidate model

enum CaptureSnapLayer: Int, Equatable, Sendable {
    case element = 0
    case window = 1
    case screenBar = 2
    case fullScreen = 3
}

struct CaptureSnapCandidate: Equatable, Sendable {
    let rect: CGRect
    let layer: CaptureSnapLayer
    let label: String
}

// MARK: - Pure snap resolver (unit-testable)

enum CaptureSnapResolver {
    /// Builds an ordered, deduplicated hierarchy of snap candidates under `point` (from smallest
    /// UI element up to window and full screen) so the user can step layers with the scroll wheel.
    static func candidates(
        at point: CGPoint,
        windows: [CaptureSnapCandidate],
        axBoxes: [CaptureSnapCandidate],
        fullScreenBounds: CGRect
    ) -> [CaptureSnapCandidate] {
        var result: [CaptureSnapCandidate] = []

        func appendIfDistinct(_ candidate: CaptureSnapCandidate) {
            let clipped = candidate.rect.intersection(fullScreenBounds)
            guard !clipped.isNull, clipped.width >= 12, clipped.height >= 12 else { return }
            let normalized = CaptureSnapCandidate(
                rect: clipped.integral,
                layer: candidate.layer,
                label: candidate.label
            )
            let duplicate = result.contains { existing in
                abs(existing.rect.minX - normalized.rect.minX) <= 3 &&
                abs(existing.rect.minY - normalized.rect.minY) <= 3 &&
                abs(existing.rect.width - normalized.rect.width) <= 3 &&
                abs(existing.rect.height - normalized.rect.height) <= 3
            }
            if !duplicate {
                result.append(normalized)
            }
        }

        // 1. Smallest-to-largest AX elements containing point.
        let matchingAX = axBoxes
            .filter { $0.rect.contains(point) }
            .sorted { ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height) }
        for box in matchingAX {
            appendIfDistinct(box)
        }

        // 2. Topmost distinct on-screen windows containing point (up to 3 layers for scroll stepping).
        var addedWindows = 0
        for win in windows where win.rect.contains(point) {
            let before = result.count
            appendIfDistinct(win)
            if result.count > before {
                addedWindows += 1
                if addedWindows >= 3 { break }
            }
        }

        // 3. Full screen fallback.
        appendIfDistinct(CaptureSnapCandidate(rect: fullScreenBounds, layer: .fullScreen, label: "全屏"))
        return result
    }
}

// MARK: - Live region detector

final class CaptureRegionDetector {
    private struct WindowSnapshot {
        let candidate: CaptureSnapCandidate
        let ownerPID: pid_t
    }

    private let screenFrame: NSRect
    private let primaryScreenHeight: CGFloat
    private let windowSnapshots: [WindowSnapshot]
    private var windows: [CaptureSnapCandidate] { windowSnapshots.map(\.candidate) }
    private var lastAXProbePoint: CGPoint?
    private var cachedAXBoxes: [CaptureSnapCandidate] = []
    private let axQueue = DispatchQueue(label: "com.ben.bench.capture.axprobe", qos: .userInteractive)
    private let generationLock = NSLock()
    private var latestGeneration: UInt64 = 0

    init(screen: NSScreen) {
        self.screenFrame = screen.frame
        self.primaryScreenHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        self.windowSnapshots = Self.snapshotWindows(
            screenFrame: screen.frame,
            primaryScreenHeight: self.primaryScreenHeight
        )
    }

    /// Returns ordered window + cached-AX candidates under `localPoint` immediately (<0.1ms)
    /// without ever blocking the main thread on AX IPC.
    func candidates(at localPoint: CGPoint) -> [CaptureSnapCandidate] {
        let bounds = CGRect(origin: .zero, size: screenFrame.size)
        var axBoxes: [CaptureSnapCandidate] = []
        if let last = lastAXProbePoint, hypot(localPoint.x - last.x, localPoint.y - last.y) <= 12.0 {
            axBoxes = cachedAXBoxes
        }
        return CaptureSnapResolver.candidates(
            at: localPoint,
            windows: windows,
            axBoxes: axBoxes,
            fullScreenBounds: bounds
        )
    }

    /// Probes AX UI controls off the main thread. Superseded probes check `latestGeneration`
    /// BEFORE touching AX IPC, preventing queue pile-ups over slow Electron/browser apps.
    func probeAXAsync(at localPoint: CGPoint, completion: @escaping @MainActor ([CaptureSnapCandidate]) -> Void) {
        guard AXIsProcessTrusted() else { return }
        if let last = lastAXProbePoint, hypot(localPoint.x - last.x, localPoint.y - last.y) < 8.0 {
            return
        }
        guard let targetPID = windowSnapshots.first(where: { $0.candidate.rect.contains(localPoint) })?.ownerPID else {
            return
        }
        lastAXProbePoint = localPoint
        let gen: UInt64 = generationLock.withLock {
            latestGeneration &+= 1
            return latestGeneration
        }
        let sFrame = screenFrame
        let primaryH = primaryScreenHeight
        let allWindows = windows
        let bounds = CGRect(origin: .zero, size: sFrame.size)

        axQueue.async { [weak self] in
            guard let self else { return }
            let stillCurrent = self.generationLock.withLock { self.latestGeneration == gen }
            guard stillCurrent else { return }

            let boxes = Self.probeAXHierarchyStatic(
                at: localPoint,
                targetPID: targetPID,
                screenFrame: sFrame,
                primaryScreenHeight: primaryH
            )
            let stillCurrentAfter = self.generationLock.withLock { self.latestGeneration == gen }
            guard stillCurrentAfter else { return }

            let merged = CaptureSnapResolver.candidates(
                at: localPoint,
                windows: allWindows,
                axBoxes: boxes,
                fullScreenBounds: bounds
            )
            DispatchQueue.main.async {
                guard self.generationLock.withLock({ self.latestGeneration == gen }) else { return }
                self.cachedAXBoxes = boxes
                completion(merged)
            }
        }
    }

    private static func probeAXHierarchyStatic(
        at localPoint: CGPoint,
        targetPID: pid_t,
        screenFrame: NSRect,
        primaryScreenHeight: CGFloat
    ) -> [CaptureSnapCandidate] {
        let screenQuartzMinY = primaryScreenHeight - screenFrame.maxY
        let globalQuartzX = Float(screenFrame.minX + localPoint.x)
        let globalQuartzY = Float(screenQuartzMinY + localPoint.y)

        let appElement = AXUIElementCreateApplication(targetPID)
        var elementRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement, globalQuartzX, globalQuartzY, &elementRef) == .success,
              let startElement = elementRef else {
            return []
        }

        var boxes: [CaptureSnapCandidate] = []
        var current: AXUIElement? = startElement
        var depth = 0
        let fullArea = screenFrame.width * screenFrame.height

        while let el = current, depth < 5 {
            if let quartzRect = axFrameStatic(of: el) {
                let localRect = CGRect(
                    x: quartzRect.minX - screenFrame.minX,
                    y: quartzRect.minY - screenQuartzMinY,
                    width: quartzRect.width,
                    height: quartzRect.height
                )
                let area = localRect.width * localRect.height
                if localRect.width >= 16, localRect.height >= 16, area < fullArea * 0.96 {
                    boxes.append(CaptureSnapCandidate(rect: localRect, layer: .element, label: "控件"))
                }
            }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parent = parentValue,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = unsafeBitCast(parent, to: AXUIElement.self)
            depth += 1
        }
        return boxes
    }

    private static func axFrameStatic(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(posVal, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeBitCast(sizeVal, to: AXValue.self), .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    /// Pure window metadata filter (unit-testable) to drop invisible full-screen macOS system
    /// backing windows (Dock, Wallpaper, WindowManager, Finder desktop) that otherwise hijack snap.
    static func shouldIncludeWindow(
        ownerName: String,
        windowTitle: String?,
        layer: Int,
        alpha: Double,
        clippedRect: CGRect,
        screenSize: CGSize
    ) -> Bool {
        guard alpha > 0.05, clippedRect.width >= 20, clippedRect.height >= 20 else { return false }
        let fullArea = max(1, screenSize.width * screenSize.height)
        let areaRatio = (clippedRect.width * clippedRect.height) / fullArea

        let ignoredSystemOwners: Set<String> = [
            "Wallpaper",
            "WallpaperVideoExtension",
            "WindowManager",
            "ScreenSaverEngine",
            "UniversalControl",
            "NotificationCenter"
        ]
        if ignoredSystemOwners.contains(ownerName) {
            return false
        }

        // Window Server menu bar strip is valid (thin top bar), but full-screen Window Server overlays are not.
        if ownerName == "Window Server" {
            return clippedRect.height <= 48 && clippedRect.minY <= 4
        }

        // Dock has a full-screen invisible layer-20 window on macOS Sonoma/Sequoia; keep only the actual Dock bar.
        if ownerName == "Dock" {
            return areaRatio < 0.25
        }

        // Finder's untitled desktop backdrop covers the entire screen.
        if ownerName == "Finder", (windowTitle ?? "").isEmpty, areaRatio >= 0.96 {
            return false
        }

        // Non-normal layers (status/floating overlays) are only kept if they are compact UI bars/panels.
        if layer != 0 {
            return layer > 0 && layer <= 25 && areaRatio < 0.35
        }

        return true
    }

    private static func snapshotWindows(
        screenFrame: NSRect,
        primaryScreenHeight: CGFloat
    ) -> [WindowSnapshot] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let screenQuartzMinY = primaryScreenHeight - screenFrame.maxY
        let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        var result: [WindowSnapshot] = []
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != selfPID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let alpha = entry[kCGWindowAlpha as String] as? Double,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: dict) else {
                continue
            }

            let localRect = CGRect(
                x: quartzBounds.minX - screenFrame.minX,
                y: quartzBounds.minY - screenQuartzMinY,
                width: quartzBounds.width,
                height: quartzBounds.height
            )
            let clipped = localRect.intersection(CGRect(origin: .zero, size: screenFrame.size))
            guard !clipped.isNull else { continue }

            let owner = (entry[kCGWindowOwnerName as String] as? String) ?? "窗口"
            let title = entry[kCGWindowName as String] as? String
            guard shouldIncludeWindow(
                ownerName: owner,
                windowTitle: title,
                layer: layer,
                alpha: alpha,
                clippedRect: clipped,
                screenSize: screenFrame.size
            ) else {
                continue
            }

            let snapLayer: CaptureSnapLayer = (layer >= 20 || owner == "Dock" || owner == "Window Server") ? .screenBar : .window
            result.append(WindowSnapshot(
                candidate: CaptureSnapCandidate(rect: clipped, layer: snapLayer, label: owner),
                ownerPID: pid
            ))
        }
        return result
    }
}
