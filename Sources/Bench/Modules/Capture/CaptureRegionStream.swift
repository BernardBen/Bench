import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Shared ScreenCaptureKit region stream engine used by both `CaptureRecordingSession`
/// and `CaptureLongShotSession`. Centralizes:
/// - Clamped `sourceRect` & aspect-preserving `evenDimension` pixel sizing
/// - Own-PID window exclusion (with explicit opt-in exceptions like click-ripple overlay)
/// - `SCStreamDelegate` error propagation so sessions never hang on display sleep/disconnect
/// - `.complete` frame status filtering and separate video/audio dispatch queues
@MainActor
final class CaptureRegionStream: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Geometry {
        let sourceRect: CGRect
        let pixelWidth: Int
        let pixelHeight: Int
        let scaleFactor: CGFloat
    }

    struct Configuration {
        let screen: NSScreen
        let regionInScreenAppKit: NSRect
        let fps: Int
        let showsCursor: Bool
        let capturesAudio: Bool
        let includedOwnWindowNumbers: Set<Int>
    }

    static func computeGeometry(
        screen: NSScreen,
        regionInScreenAppKit: NSRect,
        requireEvenDimensions: Bool
    ) -> Geometry {
        let scale = max(1.0, screen.backingScaleFactor)
        let localX = max(0, regionInScreenAppKit.minX - screen.frame.minX)
        let localY = max(0, screen.frame.maxY - regionInScreenAppKit.maxY)
        let clampedW = max(16, min(screen.frame.width - localX, regionInScreenAppKit.width))
        let clampedH = max(16, min(screen.frame.height - localY, regionInScreenAppKit.height))
        let sourceRect = CGRect(x: localX, y: localY, width: clampedW, height: clampedH)

        let rawW = Int(round(clampedW * scale))
        let rawH = Int(round(clampedH * scale))
        let pw = requireEvenDimensions ? CaptureRecordingOptions.evenDimension(rawW) : max(16, rawW)
        let ph = requireEvenDimensions ? CaptureRecordingOptions.evenDimension(rawH) : max(16, rawH)
        return Geometry(sourceRect: sourceRect, pixelWidth: pw, pixelHeight: ph, scaleFactor: scale)
    }

    private let videoQueue: DispatchQueue
    private let audioQueue: DispatchQueue
    private let onVideoFrame: @Sendable (CMSampleBuffer) -> Void
    private let onAudioSample: (@Sendable (CMSampleBuffer) -> Void)?
    private let onStreamError: @MainActor (Error) -> Void

    private var stream: SCStream?
    private var isStopping = false

    init(
        label: String,
        onVideoFrame: @escaping @Sendable (CMSampleBuffer) -> Void,
        onAudioSample: (@Sendable (CMSampleBuffer) -> Void)? = nil,
        onStreamError: @escaping @MainActor (Error) -> Void
    ) {
        self.videoQueue = DispatchQueue(label: "com.ben.bench.capture.\(label).video", qos: .userInitiated)
        self.audioQueue = DispatchQueue(label: "com.ben.bench.capture.\(label).audio", qos: .userInitiated)
        self.onVideoFrame = onVideoFrame
        self.onAudioSample = onAudioSample
        self.onStreamError = onStreamError
        super.init()
    }

    func start(config: Configuration, geometry: Geometry) async throws {
        guard !isStopping else { throw CancellationError() }
        guard let displayID = ScreenCaptureService.displayID(for: config.screen) else {
            throw NSError(domain: "BenchCapture", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到目标显示器"])
        }

        // Flush CoreAnimation transactions so freshly ordered overlay panels are visible to WindowServer.
        CATransaction.flush()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !isStopping else { throw CancellationError() }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw NSError(domain: "BenchCapture", code: -2, userInfo: [NSLocalizedDescriptionKey: "ScreenCaptureKit 未找到显示器"])
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedWindows = content.windows.filter { win in
            guard win.owningApplication?.processID == ownPID else { return false }
            return !config.includedOwnWindowNumbers.contains(Int(win.windowID))
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

        let scCfg = SCStreamConfiguration()
        scCfg.sourceRect = geometry.sourceRect
        scCfg.width = geometry.pixelWidth
        scCfg.height = geometry.pixelHeight
        scCfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, config.fps)))
        scCfg.pixelFormat = kCVPixelFormatType_32BGRA
        scCfg.colorSpaceName = CGColorSpace.displayP3
        scCfg.showsCursor = config.showsCursor
        scCfg.capturesAudio = config.capturesAudio

        let scStream = SCStream(filter: filter, configuration: scCfg, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if config.capturesAudio {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await scStream.startCapture()
        if isStopping {
            try? await scStream.stopCapture()
            throw CancellationError()
        }
        self.stream = scStream
    }

    func stop() async {
        isStopping = true
        let active = stream
        stream = nil
        if let active {
            try? await active.stopCapture()
        }
    }

    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        switch type {
        case .screen:
            // Filter out non-frame SCStream status buffers (.idle, .blank, .suspended, .started).
            guard Self.isCompleteVideoFrame(sampleBuffer) else { return }
            onVideoFrame(sampleBuffer)
        case .audio:
            onAudioSample?(sampleBuffer)
        default:
            break
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.isStopping else { return }
            self.isStopping = true
            self.stream = nil
            self.onStreamError(error)
        }
    }

    private nonisolated static func isCompleteVideoFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let rawStatus = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return CMSampleBufferGetImageBuffer(sampleBuffer) != nil
        }
        return status == .complete && CMSampleBufferGetImageBuffer(sampleBuffer) != nil
    }
}
