import AppKit
import Foundation

/// Background icon extraction for Launchpad. The operation queue is deliberately
/// small: NSWorkspace icon lookup can touch LaunchServices and decoding an app
/// icon is comparatively expensive. The cache supplies its own maximum of four
/// outstanding requests; this queue supplies a second, process-local bound of two
/// actual rasterizations.
///
/// The returned PNG is a bounded 256x256 raster. The cache eagerly decodes that
/// bounded payload on its worker before creating the final AppKit wrapper.
/// Neither NSWorkspace lookup nor icon rasterization runs on the main actor.
final class LaunchpadIconLoader: @unchecked Sendable {
    static let shared = LaunchpadIconLoader()

    private let queue: OperationQueue

    private init() {
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        queue.name = "com.bench.launchpad.icon-rasterization"
    }

    func loadData(for app: LaunchpadApp) async -> Data? {
        await withCheckedContinuation { continuation in
            // Do not cancel an enqueued operation from the task cancellation
            // handler: OperationQueue may then skip `main`, leaving a checked
            // continuation suspended forever. The cache ignores late completion
            // after cancellation and the queue remains bounded at two workers.
            let operation = IconOperation(app: app) { data in
                continuation.resume(returning: data)
            }
            queue.addOperation(operation)
        }
    }

    private final class IconOperation: Operation, @unchecked Sendable {
        let app: LaunchpadApp
        let completion: @Sendable (Data?) -> Void

        init(app: LaunchpadApp, completion: @escaping @Sendable (Data?) -> Void) {
            self.app = app
            self.completion = completion
            super.init()
        }

        override func main() {
            guard !isCancelled else {
                completion(nil)
                return
            }
            let data = autoreleasepool {
                let icon = NSWorkspace.shared.icon(forFile: app.url.path)
                return LaunchpadIconLoader.rasterizedPNG(icon)
            }
            completion(data)
        }
    }

    private static func rasterizedPNG(_ image: NSImage) -> Data? {
        let targetDimension = 256
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { return nil }

        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetDimension,
            pixelsHigh: targetDimension,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        bitmap.size = NSSize(width: CGFloat(targetDimension), height: CGFloat(targetDimension))
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = NSImageInterpolation.high
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: CGFloat(targetDimension), height: CGFloat(targetDimension)).fill()

        let sourceSize = image.size
        let aspect = sourceSize.width / sourceSize.height
        let drawRect: NSRect
        if aspect >= 1 {
            let height = CGFloat(targetDimension) / aspect
            drawRect = NSRect(x: 0, y: (CGFloat(targetDimension) - height) / 2,
                              width: CGFloat(targetDimension), height: height)
        } else {
            let width = CGFloat(targetDimension) * aspect
            drawRect = NSRect(x: (CGFloat(targetDimension) - width) / 2, y: 0,
                              width: width, height: CGFloat(targetDimension))
        }
        image.draw(in: drawRect, from: NSRect(origin: .zero, size: sourceSize),
                   operation: .copy, fraction: 1)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        return bitmap.representation(using: .png, properties: [:])
    }
}
