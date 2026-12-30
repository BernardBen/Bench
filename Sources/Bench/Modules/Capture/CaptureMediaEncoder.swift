import AVFoundation
import Compression
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Recording format & options

enum CaptureRecordingFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4
    case gif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        }
    }

    var fileExtension: String { rawValue }
}

struct CaptureRecordingOptions: Equatable, Sendable {
    var format: CaptureRecordingFormat = .mp4
    var fps: Int = 30
    var captureSystemAudio: Bool = true
    var showClickRipple: Bool = true

    static func evenDimension(_ value: Int) -> Int {
        let clamped = max(16, value)
        return clamped % 2 == 0 ? clamped : clamped - 1
    }
}

// MARK: - LZ4 Disk Spooler for constant-memory GIF recording

final class CaptureGIFDiskSpooler {
    struct FrameRecord {
        let offset: UInt64
        let compressedLength: Int
        let uncompressedLength: Int
        let delay: Double
    }

    let spoolURL: URL
    let width: Int
    let height: Int
    let bytesPerRow: Int

    private var fileHandle: FileHandle?
    private(set) var frames: [FrameRecord] = []

    init?(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.bytesPerRow = width * 4
        let spoolDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BenchCaptureTemp/spool", isDirectory: true)
        try? FileManager.default.createDirectory(at: spoolDir, withIntermediateDirectories: true)
        let url = spoolDir.appendingPathComponent("Bench-GIFSpool-\(UUID().uuidString).lz4")
        self.spoolURL = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.fileHandle = handle
    }

    deinit {
        cleanup()
    }

    func appendBGRA(_ data: Data, delay: Double) -> Bool {
        guard let handle = fileHandle else { return false }
        let uncompressedCount = data.count
        let dstCapacity = max(64, uncompressedCount + (uncompressedCount / 16) + 64)
        var dst = Data(count: dstCapacity)

        let compressedSize = data.withUnsafeBytes { srcBuf -> Int in
            dst.withUnsafeMutableBytes { dstBuf -> Int in
                guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress,
                      let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstPtr, dstCapacity,
                    srcPtr, uncompressedCount,
                    nil, COMPRESSION_LZ4
                )
            }
        }
        guard compressedSize > 0 else { return false }
        dst.count = compressedSize

        let offset = handle.offsetInFile
        do {
            try handle.write(contentsOf: dst)
            frames.append(FrameRecord(
                offset: offset,
                compressedLength: compressedSize,
                uncompressedLength: uncompressedCount,
                delay: max(0.04, delay)
            ))
            return true
        } catch {
            return false
        }
    }

    func finalizeGIF(to outputURL: URL) -> Bool {
        try? fileHandle?.close()
        fileHandle = nil
        defer { cleanup() }

        guard !frames.isEmpty,
              let readHandle = try? FileHandle(forReadingFrom: spoolURL),
              let dest = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.gif.identifier as CFString,
                frames.count,
                nil
              ) else { return false }
        defer { try? readHandle.close() }

        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        var rawBuffer = Data(count: bytesPerRow * height)

        for record in frames {
            do {
                try readHandle.seek(toOffset: record.offset)
                guard let compressed = try readHandle.read(upToCount: record.compressedLength) else { continue }
                let decoded = compressed.withUnsafeBytes { srcBuf -> Int in
                    rawBuffer.withUnsafeMutableBytes { dstBuf -> Int in
                        guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress,
                              let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                        return compression_decode_buffer(
                            dstPtr, record.uncompressedLength,
                            srcPtr, compressed.count,
                            nil, COMPRESSION_LZ4
                        )
                    }
                }
                guard decoded == record.uncompressedLength else { continue }
                guard let provider = CGDataProvider(data: rawBuffer as CFData),
                      let image = CGImage(
                        width: width,
                        height: height,
                        bitsPerComponent: 8,
                        bitsPerPixel: 32,
                        bytesPerRow: bytesPerRow,
                        space: colorSpace,
                        bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                        provider: provider,
                        decode: nil,
                        shouldInterpolate: false,
                        intent: .defaultIntent
                      ) else { continue }

                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: record.delay,
                        kCGImagePropertyGIFUnclampedDelayTime: record.delay
                    ]
                ]
                CGImageDestinationAddImage(dest, image, frameProps as CFDictionary)
            } catch {
                continue
            }
        }
        return CGImageDestinationFinalize(dest)
    }

    func cleanup() {
        try? fileHandle?.close()
        fileHandle = nil
        try? FileManager.default.removeItem(at: spoolURL)
    }
}

// MARK: - Native MP4 / GIF media encoder

final class CaptureMediaEncoder: @unchecked Sendable {
    let outputURL: URL
    let options: CaptureRecordingOptions
    let pixelWidth: Int
    let pixelHeight: Int

    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false
    private var sessionStartPTS: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastErrorDescription: String?
    private var isFinished = false

    private var gifSpooler: CaptureGIFDiskSpooler?
    private var pendingGIFFrame: (bgra: Data, timestamp: CFTimeInterval)?
    private let gifMinInterval: CFTimeInterval

    init?(outputURL: URL, width: Int, height: Int, options: CaptureRecordingOptions) {
        self.outputURL = outputURL
        self.options = options
        self.pixelWidth = CaptureRecordingOptions.evenDimension(width)
        self.pixelHeight = CaptureRecordingOptions.evenDimension(height)
        self.gifMinInterval = 1.0 / Double(max(1, options.fps))

        try? FileManager.default.removeItem(at: outputURL)

        switch options.format {
        case .mp4:
            guard let assetWriter = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
                return nil
            }
            let bitrate = max(2_500_000, min(14_000_000, pixelWidth * pixelHeight * 5))
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: pixelWidth,
                AVVideoHeightKey: pixelHeight,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: options.fps,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true

            let sourceAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: pixelWidth,
                kCVPixelBufferHeightKey as String: pixelHeight
            ]
            let vAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: sourceAttrs
            )

            guard assetWriter.canAdd(vInput) else { return nil }
            assetWriter.add(vInput)

            if options.captureSystemAudio {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                if assetWriter.canAdd(aInput) {
                    assetWriter.add(aInput)
                    self.audioInput = aInput
                }
            }

            guard assetWriter.startWriting() else { return nil }
            self.writer = assetWriter
            self.videoInput = vInput
            self.adaptor = vAdaptor

        case .gif:
            // Cap GIF width at 720px so ImageIO finalization stays snappy and file size stays compact.
            let scale = min(1.0, 720.0 / Double(max(1, pixelWidth)))
            let gw = CaptureRecordingOptions.evenDimension(Int(Double(pixelWidth) * scale))
            let gh = CaptureRecordingOptions.evenDimension(Int(Double(pixelHeight) * scale))
            guard let spooler = CaptureGIFDiskSpooler(width: gw, height: gh) else { return nil }
            self.gifSpooler = spooler
        }
    }

    func appendVideo(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        switch options.format {
        case .mp4:
            guard let writer, let videoInput, let adaptor else { return }
            if writer.status == .failed {
                lastErrorDescription = writer.error?.localizedDescription ?? "视频编码器异常"
                return
            }
            guard writer.status == .writing else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid, pts.isNumeric else { return }
            if lastVideoPTS.isValid, CMTimeCompare(pts, lastVideoPTS) <= 0 {
                return
            }

            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStartPTS = pts
                sessionStarted = true
            }
            if videoInput.isReadyForMoreMediaData {
                if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                    lastVideoPTS = pts
                } else if writer.status == .failed {
                    lastErrorDescription = writer.error?.localizedDescription ?? "视频帧写入失败"
                }
            }

        case .gif:
            guard let spooler = gifSpooler else { return }
            let now = CACurrentMediaTime()
            if let pending = pendingGIFFrame, now - pending.timestamp < gifMinInterval {
                return
            }
            guard let bgra = Self.scaledBGRA(
                from: pixelBuffer,
                targetWidth: spooler.width,
                targetHeight: spooler.height
            ) else { return }

            if let pending = pendingGIFFrame {
                let realDelay = min(3.0, max(gifMinInterval, now - pending.timestamp))
                _ = spooler.appendBGRA(pending.bgra, delay: realDelay)
            }
            pendingGIFFrame = (bgra, now)
        }
    }

    func appendAudio(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, options.format == .mp4, sessionStarted,
              let writer, writer.status == .writing,
              let audioInput, audioInput.isReadyForMoreMediaData else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, pts.isNumeric, CMTimeCompare(pts, sessionStartPTS) >= 0 else { return }
        _ = audioInput.append(sampleBuffer)
    }

    private struct FinishSnapshot: @unchecked Sendable {
        let format: CaptureRecordingFormat
        let writer: AVAssetWriter?
        let videoInput: AVAssetWriterInput?
        let audioInput: AVAssetWriterInput?
        let sessionStarted: Bool
        let lastError: String?
        let gifSpooler: CaptureGIFDiskSpooler?
        let pendingGIF: (bgra: Data, timestamp: CFTimeInterval)?
    }

    private func takeFinishSnapshot() -> FinishSnapshot? {
        lock.withLock {
            guard !isFinished else { return nil }
            isFinished = true
            let snap = FinishSnapshot(
                format: options.format,
                writer: writer,
                videoInput: videoInput,
                audioInput: audioInput,
                sessionStarted: sessionStarted,
                lastError: lastErrorDescription,
                gifSpooler: gifSpooler,
                pendingGIF: pendingGIFFrame
            )
            pendingGIFFrame = nil
            return snap
        }
    }

    func finish() async -> (url: URL?, error: String?) {
        guard let snap = takeFinishSnapshot() else { return (nil, nil) }

        switch snap.format {
        case .mp4:
            guard let activeWriter = snap.writer, snap.sessionStarted else {
                snap.writer?.cancelWriting()
                try? FileManager.default.removeItem(at: outputURL)
                return (nil, snap.lastError ?? "未采集到视频画面")
            }
            snap.videoInput?.markAsFinished()
            snap.audioInput?.markAsFinished()
            await activeWriter.finishWriting()
            if activeWriter.status == .completed {
                return (outputURL, nil)
            }
            let err = activeWriter.error?.localizedDescription ?? snap.lastError ?? "MP4 封装失败"
            try? FileManager.default.removeItem(at: outputURL)
            return (nil, err)

        case .gif:
            let outURL = outputURL
            let spooler = snap.gifSpooler
            let pending = snap.pendingGIF
            let minInterval = gifMinInterval
            return await Task.detached(priority: .userInitiated) {
                guard let spooler else { return (nil, "GIF 缓冲区未初始化") }
                if let pending {
                    let tailDelay = max(minInterval, min(1.0, CACurrentMediaTime() - pending.timestamp))
                    _ = spooler.appendBGRA(pending.bgra, delay: tailDelay)
                }
                guard spooler.finalizeGIF(to: outURL) else {
                    try? FileManager.default.removeItem(at: outURL)
                    return (nil, "GIF 编码失败")
                }
                return (outURL, nil)
            }.value
        }
    }

    func cancel() {
        lock.lock()
        isFinished = true
        let activeWriter = writer
        let spooler = gifSpooler
        pendingGIFFrame = nil
        lock.unlock()

        activeWriter?.cancelWriting()
        spooler?.cleanup()
        try? FileManager.default.removeItem(at: outputURL)
    }

    private static func scaledBGRA(from pixelBuffer: CVPixelBuffer, targetWidth: Int, targetHeight: Int) -> Data? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let srcCtx = CGContext(
            data: srcBase,
            width: srcW,
            height: srcH,
            bitsPerComponent: 8,
            bytesPerRow: srcBytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let srcImg = srcCtx.makeImage() else { return nil }

        var dstData = Data(count: targetWidth * targetHeight * 4)
        let drawn = dstData.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let dstCtx = CGContext(
                    data: base,
                    width: targetWidth,
                    height: targetHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: targetWidth * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            dstCtx.interpolationQuality = .medium
            dstCtx.draw(srcImg, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return true
        }
        return drawn ? dstData : nil
    }
}
