import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

// MARK: - Sampled color for magnifier

struct CaptureSampledColor: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    var hexString: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }

    var rgbString: String {
        "rgb(\(red), \(green), \(blue))"
    }

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(red) / 255.0,
            green: CGFloat(green) / 255.0,
            blue: CGFloat(blue) / 255.0,
            alpha: 1.0
        )
    }
}

// MARK: - Captured display snapshot

struct CapturedDisplayFrame {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let image: CGImage
    let scaleFactor: CGFloat
    let logicalFrame: NSRect
}

// MARK: - Screen capture service

enum ScreenCaptureService {
    static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @MainActor
    static func activeScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    /// Synchronous ~15ms direct framebuffer capture used ONLY when no visible Bench windows
    /// intersect the target screen (preventing Bench settings/pins/toasts from leaking into captures).
    @MainActor
    static func captureDisplayImmediate(screen: NSScreen) -> CapturedDisplayFrame? {
        let hasVisibleOwnWindow = NSApp.windows.contains { win in
            guard win.isVisible, win.alphaValue > 0.05, win.frame.width > 10, win.frame.height > 10 else {
                return false
            }
            // Ignore macOS status bar backing windows
            let className = NSStringFromClass(type(of: win))
            if className.contains("StatusBar") { return false }
            return win.frame.intersects(screen.frame)
        }
        guard !hasVisibleOwnWindow else { return nil }
        guard let targetID = displayID(for: screen),
              let fastImage = CGDisplayCreateImage(targetID) else { return nil }
        return CapturedDisplayFrame(
            screen: screen,
            displayID: targetID,
            image: fastImage,
            scaleFactor: max(1.0, screen.backingScaleFactor),
            logicalFrame: screen.frame
        )
    }

    /// Captures a crisp Retina snapshot of the target display (async ScreenCaptureKit fallback).
    @MainActor
    static func captureDisplay(screen: NSScreen) async -> CapturedDisplayFrame? {
        if let immediate = captureDisplayImmediate(screen: screen) {
            return immediate
        }
        guard let targetID = displayID(for: screen) else { return nil }
        let scale = max(1.0, screen.backingScaleFactor)

        if #available(macOS 14.0, *) {
            if let cgImage = await captureViaScreenCaptureKit(displayID: targetID, scale: scale) {
                return CapturedDisplayFrame(
                    screen: screen,
                    displayID: targetID,
                    image: cgImage,
                    scaleFactor: scale,
                    logicalFrame: screen.frame
                )
            }
        }
        return nil
    }

    @available(macOS 14.0, *)
    private static func captureViaScreenCaptureKit(displayID: CGDirectDisplayID, scale: CGFloat) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

            let config = SCStreamConfiguration()
            config.width = Int(round(CGFloat(display.width) * scale))
            config.height = Int(round(CGFloat(display.height) * scale))
            config.showsCursor = false
            config.capturesAudio = false
            config.colorSpaceName = CGColorSpace.displayP3

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }

    /// Crops a logical rect (top-left origin in overlay view coordinates) out of a Retina CGImage.
    static func crop(image: CGImage, logicalRect: CGRect, viewSize: CGSize) -> CGImage? {
        guard viewSize.width > 0, viewSize.height > 0,
              logicalRect.width >= 1, logicalRect.height >= 1 else { return nil }

        let scaleX = CGFloat(image.width) / viewSize.width
        let scaleY = CGFloat(image.height) / viewSize.height
        let pixelRect = CGRect(
            x: floor(logicalRect.minX * scaleX),
            y: floor(logicalRect.minY * scaleY),
            width: max(1, round(logicalRect.width * scaleX)),
            height: max(1, round(logicalRect.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else { return nil }
        return image.cropping(to: pixelRect)
    }

    /// Samples a single RGB pixel from a CGImage at a flipped logical point (top-left origin).
    static func sampleColor(in image: CGImage, logicalPoint: CGPoint, viewSize: CGSize) -> CaptureSampledColor? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let px = Int(floor(logicalPoint.x * CGFloat(image.width) / viewSize.width))
        let py = Int(floor(logicalPoint.y * CGFloat(image.height) / viewSize.height))
        guard px >= 0, py >= 0, px < image.width, py < image.height else { return nil }

        guard let pixelCrop = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.draw(pixelCrop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CaptureSampledColor(red: pixel[0], green: pixel[1], blue: pixel[2])
    }
}
