import AppKit
import CoreGraphics
import Foundation

private final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Manages a single fullscreen frozen capture session and immediately releases the
/// backing CGImage and overlay window when the session ends.
@MainActor
final class CaptureOverlayController {
    var onCopyImage: ((CGImage, CGFloat) -> Void)?
    var onSaveImage: ((CGImage, CGFloat) -> Void)?
    var onPinImage: ((CGImage, CGFloat, NSRect) -> Void)?
    var onOCRImage: ((CGImage, CGFloat, NSRect) -> Void)?
    var onTranslateImage: ((CGImage, CGFloat, CaptureResultInitialMode) -> Void)?
    var onStartLongShot: ((NSScreen, NSRect) -> Void)?
    var onStartRecording: ((NSScreen, NSRect, CaptureRecordingFormat, Bool) -> Void)?
    var onRecordingConfigChanged: ((CaptureRecordingFormat, Bool) -> Void)?
    var onColorCopied: ((String) -> Void)?

    private var window: CaptureOverlayWindow?
    var isActive: Bool { window != nil }

    func present(
        snapshot: CapturedDisplayFrame,
        autoSnapEnabled: Bool,
        initialRecordingFormat: CaptureRecordingFormat,
        initialRecordingAudio: Bool
    ) {
        dismiss()

        let frame = snapshot.logicalFrame
        let win = CaptureOverlayWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false
        win.acceptsMouseMovedEvents = true

        let rootContainer = NSView(frame: NSRect(origin: .zero, size: frame.size))
        rootContainer.wantsLayer = true

        // GPU-backed frozen screenshot layer: drawn ONCE by CoreAnimation so 120Hz mouseMoved
        // never redraws a 5K Retina CGImage on CPU.
        let backdropView = NSView(frame: rootContainer.bounds)
        backdropView.wantsLayer = true
        backdropView.layer?.contents = snapshot.image
        backdropView.layer?.contentsScale = snapshot.scaleFactor
        backdropView.layer?.contentsGravity = .resize
        backdropView.autoresizingMask = [.width, .height]
        rootContainer.addSubview(backdropView)

        let overlayView = CaptureOverlayView(
            frame: rootContainer.bounds,
            snapshot: snapshot,
            autoSnapEnabled: autoSnapEnabled,
            initialRecordingFormat: initialRecordingFormat,
            initialRecordingAudio: initialRecordingAudio
        )
        overlayView.autoresizingMask = [.width, .height]
        overlayView.onCopyRequested = { [weak self] image, scale in
            self?.dismiss()
            self?.onCopyImage?(image, scale)
        }
        overlayView.onSaveRequested = { [weak self] image, scale in
            self?.dismiss()
            self?.onSaveImage?(image, scale)
        }
        overlayView.onPinRequested = { [weak self] image, scale, screenRect in
            self?.dismiss()
            self?.onPinImage?(image, scale, screenRect)
        }
        overlayView.onOCRRequested = { [weak self] image, scale, screenRect in
            self?.dismiss()
            self?.onOCRImage?(image, scale, screenRect)
        }
        overlayView.onTranslateRequested = { [weak self] image, scale, mode in
            self?.dismiss()
            self?.onTranslateImage?(image, scale, mode)
        }
        overlayView.onLongShotRequested = { [weak self] screen, appKitRect in
            self?.dismiss()
            self?.onStartLongShot?(screen, appKitRect)
        }
        overlayView.onRecordRequested = { [weak self] screen, appKitRect, format, audio in
            self?.dismiss()
            self?.onStartRecording?(screen, appKitRect, format, audio)
        }
        overlayView.onRecordingConfigChanged = { [weak self] format, audio in
            self?.onRecordingConfigChanged?(format, audio)
        }
        overlayView.onColorCopied = { [weak self] text in
            self?.onColorCopied?(text)
        }
        overlayView.onCancelRequested = { [weak self] in
            self?.dismiss()
        }

        rootContainer.addSubview(overlayView)
        win.contentView = rootContainer
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(overlayView)
    }

    func dismiss() {
        guard let win = window else { return }
        window = nil
        win.orderOut(nil)
        win.contentView = nil
        NSCursor.arrow.set()
    }
}
