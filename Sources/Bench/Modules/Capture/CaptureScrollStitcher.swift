import CoreGraphics
import Foundation

// MARK: - Scroll stitch outcome

enum CaptureScrollFeedResult: Equatable, Sendable {
    case initialized
    case appendedDown(deltaY: Int)
    case prependedUp(deltaY: Int)
    case unchanged
    case noOverlap
}

// MARK: - Pure bidirectional scroll stitcher (unit-testable)

/// Stitches a sequence of overlapping vertical viewport frames into a single tall CGImage.
/// - Strips floating right-edge scrollbars scaled to display `scaleFactor` (`18pt * scaleFactor`).
/// - Tracks scroll watermarks (`minOffsetY`, `maxOffsetY`) so trackpad rubber-band bounces never
///   duplicate already-captured content into the opposite end.
/// - Requires consistent non-flat sticky bands across 2 frames before latching sticky headers/footers.
/// - Maintains lightweight downscaled preview strips (~1 MB) so live preview never allocates a
///   200 MB full-resolution canvas every 120ms.
final class CaptureScrollStitcher {
    private struct Slice {
        let image: CGImage
        let previewImage: CGImage?
        var height: Int { image.height }
    }

    private struct FrameDigest {
        let width: Int
        let height: Int
        /// Compact 16-column grayscale fingerprint per row (`height * cols` bytes).
        let cols: Int
        let rows: [UInt8]
    }

    private struct HistoryEntry {
        let wasBottom: Bool
        let previousFrame: CGImage?
        let previousDigest: FrameDigest
        let previousStickyHeader: Int
        let previousStickyFooter: Int
        let previousOffsetY: Int
        let previousMinOffsetY: Int
        let previousMaxOffsetY: Int
    }

    private var baseFrame: CGImage?
    private var basePreviewFrame: CGImage?
    private var lastFrame: CGImage?
    private var lastDigest: FrameDigest?
    private var topSlices: [Slice] = []    // Upward growth order (reverse when assembling)
    private var bottomSlices: [Slice] = [] // Downward growth order
    private var historyOps: [HistoryEntry] = []

    private(set) var stickyHeaderHeight: Int = 0
    private(set) var stickyFooterHeight: Int = 0
    private var pendingStickyHeader: Int = 0
    private var pendingStickyFooter: Int = 0

    // Scroll watermark relative to initial viewport (0 = start).
    private var currentOffsetY: Int = 0
    private var minOffsetY: Int = 0
    private var maxOffsetY: Int = 0

    let maxTotalHeight: Int
    let scaleFactor: CGFloat
    private let previewMaxWidth: Int = 960

    init(maxTotalHeight: Int = 24_000, scaleFactor: CGFloat = 2.0) {
        self.maxTotalHeight = maxTotalHeight
        self.scaleFactor = max(1.0, scaleFactor)
    }

    var totalPixelHeight: Int {
        guard let baseFrame else { return 0 }
        let topH = topSlices.reduce(0) { $0 + $1.height }
        let botH = bottomSlices.reduce(0) { $0 + $1.height }
        return topH + baseFrame.height + botH
    }

    var canUndo: Bool { !historyOps.isEmpty }

    @discardableResult
    func feed(_ frame: CGImage) -> CaptureScrollFeedResult {
        guard frame.width >= 32, frame.height >= 32 else { return .unchanged }
        let scrollbarPx = Int(round(18.0 * scaleFactor))
        guard let digest = Self.makeDigest(from: frame, scrollbarStripPixels: scrollbarPx) else { return .unchanged }

        guard let prevDigest = lastDigest, let base = baseFrame else {
            baseFrame = frame
            basePreviewFrame = Self.downscale(frame, maxWidth: previewMaxWidth)
            lastFrame = frame
            lastDigest = digest
            currentOffsetY = 0
            minOffsetY = 0
            maxOffsetY = 0
            return .initialized
        }

        guard frame.width == base.width, frame.height == base.height else { return .noOverlap }
        guard totalPixelHeight < maxTotalHeight else { return .unchanged }

        let (headerH, footerH) = Self.detectStickyBands(prev: prevDigest, curr: digest)
        let activeTop = min(frame.height / 3, max(stickyHeaderHeight, headerH))
        let activeBottom = min(frame.height / 3, max(stickyFooterHeight, footerH))
        let bodyHeight = frame.height - activeTop - activeBottom
        guard bodyHeight >= 24 else { return .unchanged }

        let maxShift = Int(Double(bodyHeight) * 0.82)
        guard let shift = Self.findVerticalShift(
            prev: prevDigest,
            curr: digest,
            activeTop: activeTop,
            activeBottom: activeBottom,
            maxShift: maxShift
        ) else {
            return .noOverlap
        }

        if abs(shift) < 4 {
            return .unchanged
        }

        let prevStickyH = stickyHeaderHeight
        let prevStickyF = stickyFooterHeight

        // Require 2 consecutive consistent scroll steps before latching sticky bands.
        if stickyHeaderHeight == 0 && headerH >= 12 {
            if pendingStickyHeader > 0 && abs(pendingStickyHeader - headerH) <= 6 {
                stickyHeaderHeight = min(pendingStickyHeader, headerH)
            } else {
                pendingStickyHeader = headerH
            }
        }
        if stickyFooterHeight == 0 && footerH >= 12 {
            if pendingStickyFooter > 0 && abs(pendingStickyFooter - footerH) <= 6 {
                stickyFooterHeight = min(pendingStickyFooter, footerH)
            } else {
                pendingStickyFooter = footerH
            }
        }

        let newOffset = currentOffsetY + shift

        if shift > 0 {
            let appendDelta = newOffset - maxOffsetY
            if appendDelta < 4 {
                // Scrolled back down over already-captured content (no new bottom pixels).
                currentOffsetY = newOffset
                lastFrame = frame
                lastDigest = digest
                return .unchanged
            }
            let cropDelta = min(appendDelta, bodyHeight)
            let cropY = frame.height - activeBottom - cropDelta
            let cropRect = CGRect(x: 0, y: max(0, cropY), width: frame.width, height: cropDelta)
            guard let strip = frame.cropping(to: cropRect) else { return .noOverlap }
            bottomSlices.append(Slice(image: strip, previewImage: Self.downscale(strip, maxWidth: previewMaxWidth)))
            historyOps.append(HistoryEntry(
                wasBottom: true,
                previousFrame: lastFrame,
                previousDigest: prevDigest,
                previousStickyHeader: prevStickyH,
                previousStickyFooter: prevStickyF,
                previousOffsetY: currentOffsetY,
                previousMinOffsetY: minOffsetY,
                previousMaxOffsetY: maxOffsetY
            ))
            currentOffsetY = newOffset
            maxOffsetY = newOffset
            lastFrame = frame
            lastDigest = digest
            return .appendedDown(deltaY: cropDelta)
        } else {
            let prependDelta = minOffsetY - newOffset
            if prependDelta < 4 {
                // Trackpad bounce / scrolling up within already-captured region.
                currentOffsetY = newOffset
                lastFrame = frame
                lastDigest = digest
                return .unchanged
            }
            let cropDelta = min(prependDelta, bodyHeight)
            let cropRect = CGRect(x: 0, y: activeTop, width: frame.width, height: cropDelta)
            guard let strip = frame.cropping(to: cropRect) else { return .noOverlap }
            topSlices.append(Slice(image: strip, previewImage: Self.downscale(strip, maxWidth: previewMaxWidth)))
            historyOps.append(HistoryEntry(
                wasBottom: false,
                previousFrame: lastFrame,
                previousDigest: prevDigest,
                previousStickyHeader: prevStickyH,
                previousStickyFooter: prevStickyF,
                previousOffsetY: currentOffsetY,
                previousMinOffsetY: minOffsetY,
                previousMaxOffsetY: maxOffsetY
            ))
            currentOffsetY = newOffset
            minOffsetY = newOffset
            lastFrame = frame
            lastDigest = digest
            return .prependedUp(deltaY: cropDelta)
        }
    }

    @discardableResult
    func undoLastSegment() -> Bool {
        guard let entry = historyOps.popLast() else { return false }
        if entry.wasBottom {
            _ = bottomSlices.popLast()
        } else {
            _ = topSlices.popLast()
        }
        lastFrame = entry.previousFrame
        lastDigest = entry.previousDigest
        stickyHeaderHeight = entry.previousStickyHeader
        stickyFooterHeight = entry.previousStickyFooter
        currentOffsetY = entry.previousOffsetY
        minOffsetY = entry.previousMinOffsetY
        maxOffsetY = entry.previousMaxOffsetY
        return true
    }

    /// Fast incremental preview composited from pre-downscaled strips (~1 MB instead of ~200 MB).
    func renderPreviewImage(maxWidth: Int = 960) -> CGImage? {
        guard let base = basePreviewFrame ?? baseFrame else { return nil }
        if topSlices.isEmpty && bottomSlices.isEmpty {
            return Self.downscale(base, maxWidth: maxWidth)
        }
        let strips: [CGImage] =
            topSlices.reversed().compactMap { $0.previewImage ?? Self.downscale($0.image, maxWidth: previewMaxWidth) }
            + [base]
            + bottomSlices.compactMap { $0.previewImage ?? Self.downscale($0.image, maxWidth: previewMaxWidth) }
        let width = base.width
        let totalHeight = strips.reduce(0) { $0 + $1.height }
        guard width > 0, totalHeight > 0 else { return base }

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: base.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return base }

        var cursorFromTop = 0
        for img in strips {
            let y = totalHeight - cursorFromTop - img.height
            ctx.draw(img, in: CGRect(x: 0, y: y, width: width, height: img.height))
            cursorFromTop += img.height
        }
        guard let assembled = ctx.makeImage() else { return base }
        return assembled.width > maxWidth ? Self.downscale(assembled, maxWidth: maxWidth) : assembled
    }

    func renderStitchedImage() -> CGImage? {
        guard let base = baseFrame else { return nil }
        if topSlices.isEmpty && bottomSlices.isEmpty { return base }

        let headerH = (!topSlices.isEmpty && stickyHeaderHeight > 0 && stickyHeaderHeight < base.height / 2) ? stickyHeaderHeight : 0
        let footerH = (!bottomSlices.isEmpty && stickyFooterHeight > 0 && stickyFooterHeight < base.height / 2) ? stickyFooterHeight : 0
        let bodyH = max(1, base.height - headerH - footerH)

        let headerImg = headerH > 0 ? base.cropping(to: CGRect(x: 0, y: 0, width: base.width, height: headerH)) : nil
        let bodyImg = (headerH > 0 || footerH > 0)
            ? (base.cropping(to: CGRect(x: 0, y: headerH, width: base.width, height: bodyH)) ?? base)
            : base
        let footerImg = footerH > 0 ? base.cropping(to: CGRect(x: 0, y: base.height - footerH, width: base.width, height: footerH)) : nil

        let width = base.width
        let height = (headerImg?.height ?? 0)
            + topSlices.reduce(0) { $0 + $1.height }
            + bodyImg.height
            + bottomSlices.reduce(0) { $0 + $1.height }
            + (footerImg?.height ?? 0)
        guard width > 0, height > 0 else { return base }

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: base.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return base }

        var cursorFromTop = 0
        func drawTopDown(_ img: CGImage) {
            let y = height - cursorFromTop - img.height
            ctx.draw(img, in: CGRect(x: 0, y: y, width: img.width, height: img.height))
            cursorFromTop += img.height
        }

        if let headerImg { drawTopDown(headerImg) }
        for slice in topSlices.reversed() {
            drawTopDown(slice.image)
        }
        drawTopDown(bodyImg)
        for slice in bottomSlices {
            drawTopDown(slice.image)
        }
        if let footerImg { drawTopDown(footerImg) }
        return ctx.makeImage()
    }

    // MARK: - Digest & correlation math

    private static func downscale(_ image: CGImage, maxWidth: Int) -> CGImage {
        guard image.width > maxWidth, maxWidth > 0 else { return image }
        let scale = CGFloat(maxWidth) / CGFloat(image.width)
        let targetH = max(1, Int(round(CGFloat(image.height) * scale)))
        guard let ctx = CGContext(
            data: nil,
            width: maxWidth,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: maxWidth, height: targetH))
        return ctx.makeImage() ?? image
    }

    private static func makeDigest(from image: CGImage, scrollbarStripPixels: Int) -> FrameDigest? {
        let cols = 16
        let height = image.height
        let usableWidth = max(16, image.width - scrollbarStripPixels)
        guard let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: usableWidth, height: height)) else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: cols * height)
        let ok = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: cols,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: cols,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cols, height: height))
            return true
        }
        return ok ? FrameDigest(width: usableWidth, height: height, cols: cols, rows: buffer) : nil
    }

    private static func rowDifference(_ a: FrameDigest, rowA: Int, _ b: FrameDigest, rowB: Int) -> Int {
        let offA = rowA * a.cols
        let offB = rowB * b.cols
        var diff = 0
        for c in 0..<a.cols {
            diff += abs(Int(a.rows[offA + c]) - Int(b.rows[offB + c]))
        }
        return diff
    }

    private static func bandHasTexture(_ digest: FrameDigest, range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return false }
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        let step = max(1, range.count / 12)
        var r = range.lowerBound
        while r < range.upperBound {
            let off = r * digest.cols
            for c in 0..<digest.cols {
                let v = digest.rows[off + c]
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
            }
            r += step
        }
        return Int(maxVal) - Int(minVal) >= 12
    }

    private static func detectStickyBands(prev: FrameDigest, curr: FrameDigest) -> (header: Int, footer: Int) {
        let maxBand = prev.height / 4
        var header = 0
        while header < maxBand && rowDifference(prev, rowA: header, curr, rowB: header) <= 24 {
            header += 1
        }
        if header >= maxBand || (header > 0 && !bandHasTexture(prev, range: 0..<header)) {
            header = 0
        }

        var footer = 0
        while footer < maxBand {
            let r = prev.height - 1 - footer
            if rowDifference(prev, rowA: r, curr, rowB: r) <= 24 {
                footer += 1
            } else {
                break
            }
        }
        if footer >= maxBand || (footer > 0 && !bandHasTexture(prev, range: (prev.height - footer)..<prev.height)) {
            footer = 0
        }
        return (header, footer)
    }

    private static func findVerticalShift(
        prev: FrameDigest,
        curr: FrameDigest,
        activeTop: Int,
        activeBottom: Int,
        maxShift: Int
    ) -> Int? {
        let bodyStart = activeTop
        let bodyEnd = prev.height - activeBottom
        let bodyLen = bodyEnd - bodyStart
        guard bodyLen >= 24 else { return nil }
        // Reject completely flat/solid regions where any shift has 0 diff.
        guard bandHasTexture(prev, range: bodyStart..<bodyEnd) else { return 0 }

        func score(shift: Int) -> Double {
            let overlap = bodyLen - abs(shift)
            guard overlap >= 16 else { return .infinity }
            let step = max(1, overlap / 48)
            var totalDiff = 0
            var samples = 0
            if shift >= 0 {
                var r = 0
                while r < overlap {
                    totalDiff += rowDifference(prev, rowA: bodyStart + shift + r, curr, rowB: bodyStart + r)
                    samples += 1
                    r += step
                }
            } else {
                let s = -shift
                var r = 0
                while r < overlap {
                    totalDiff += rowDifference(prev, rowA: bodyStart + r, curr, rowB: bodyStart + s + r)
                    samples += 1
                    r += step
                }
            }
            return samples > 0 ? Double(totalDiff) / Double(samples * prev.cols) : .infinity
        }

        var bestShift = 0
        var bestScore = score(shift: 0)

        var s = -maxShift
        while s <= maxShift {
            let sc = score(shift: s)
            if sc < bestScore {
                bestScore = sc
                bestShift = s
            }
            s += 4
        }

        let refineLow = max(-maxShift, bestShift - 4)
        let refineHigh = min(maxShift, bestShift + 4)
        for cand in refineLow...refineHigh {
            let sc = score(shift: cand)
            if sc < bestScore {
                bestScore = sc
                bestShift = cand
            }
        }

        return bestScore <= 14.0 ? bestShift : nil
    }
}
