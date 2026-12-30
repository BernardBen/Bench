import AppKit
import CoreGraphics
import CoreImage
import Foundation

/// Session-scoped cache of full-screen pixellated/blurred CGImages owned by a single
/// capture overlay session (zero global ABA pointer-reuse bugs, zero multi-monitor thrashing,
/// automatically freed when the overlay dismisses).
final class CaptureRedactionCache {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private var entries: [String: CGImage] = [:]

    func filteredImage(
        backingImage: CGImage,
        viewSize: CGSize,
        filterName: String,
        logicalScale: CGFloat
    ) -> CGImage? {
        let backingScale = max(1.0, CGFloat(backingImage.width) / max(1.0, viewSize.width))
        let physicalScale = Int(round(logicalScale * backingScale))
        let key = "\(filterName)-\(physicalScale)"

        if let hit = lock.withLock({ entries[key] }) {
            return hit
        }

        let ciInput = CIImage(cgImage: backingImage)
        let clamped = ciInput.clampedToExtent()
        guard let filter = CIFilter(name: filterName) else { return nil }
        filter.setValue(clamped, forKey: kCIInputImageKey)
        if filterName == "CIPixellate" {
            filter.setValue(CGFloat(physicalScale) * 1.6, forKey: kCIInputScaleKey)
        } else {
            filter.setValue(CGFloat(physicalScale) * 0.9, forKey: kCIInputRadiusKey)
        }
        guard let output = filter.outputImage?.cropped(to: ciInput.extent),
              let rendered = Self.ciContext.createCGImage(output, from: ciInput.extent) else {
            return nil
        }

        lock.withLock { entries[key] = rendered }
        return rendered
    }

    func removeAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Renders Bench capture annotations both on screen (flipped top-left overlay coordinates)
/// and onto full-resolution Retina CGImages for export/clipboard.
enum CaptureAnnotationRenderer {
    /// Composites `annotations` (expressed in flipped overlay view coordinates) onto the
    /// cropped Retina `CGImage` corresponding to `selectionRect`, aligned 1:1 to `pixelRect`.
    static func renderComposite(
        baseImage: CGImage,
        selectionRect: CGRect,
        viewSize: CGSize,
        annotations: [CaptureAnnotation],
        redactionCache: CaptureRedactionCache? = nil
    ) -> CGImage? {
        guard viewSize.width > 0, viewSize.height > 0,
              selectionRect.width >= 1, selectionRect.height >= 1 else { return nil }

        let backingScaleX = CGFloat(baseImage.width) / viewSize.width
        let backingScaleY = CGFloat(baseImage.height) / viewSize.height
        let pixelRect = CGRect(
            x: floor(selectionRect.minX * backingScaleX),
            y: floor(selectionRect.minY * backingScaleY),
            width: max(1, round(selectionRect.width * backingScaleX)),
            height: max(1, round(selectionRect.height * backingScaleY))
        ).intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))

        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = baseImage.cropping(to: pixelRect) else {
            return nil
        }
        guard !annotations.isEmpty else { return cropped }

        let width = cropped.width
        let height = cropped.height
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return cropped }

        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Transform into exact top-left logical coordinates matching pixelRect origin (zero drift).
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: backingScaleX, y: -backingScaleY)
        ctx.translateBy(x: -pixelRect.minX / backingScaleX, y: -pixelRect.minY / backingScaleY)

        let cache = redactionCache ?? CaptureRedactionCache()
        drawAnnotations(
            annotations,
            in: ctx,
            backingImage: baseImage,
            viewSize: viewSize,
            redactionCache: cache
        )
        ctx.restoreGState()

        return ctx.makeImage() ?? cropped
    }

    /// Draws annotations in a flipped (top-left origin) logical CGContext.
    static func drawAnnotations(
        _ annotations: [CaptureAnnotation],
        in ctx: CGContext,
        backingImage: CGImage,
        viewSize: CGSize,
        redactionCache: CaptureRedactionCache
    ) {
        // Render all spotlight cutouts as a single unified dim mask first so multiple spotlights
        // never dim each other and subsequent arrows/labels remain bright on top.
        let spotlights = annotations.filter { $0.tool == .spotlight }
        let validSpotlights = spotlights.filter {
            let r = $0.normalizedRect
            return r.width >= 4 && r.height >= 4
        }
        if !validSpotlights.isEmpty {
            ctx.saveGState()
            let maskPath = CGMutablePath()
            maskPath.addRect(CGRect(origin: .zero, size: viewSize))
            for sp in validSpotlights {
                let r = sp.normalizedRect
                let cr = min(8.0, min(r.width, r.height) * 0.25)
                maskPath.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
            }
            let dimAlpha = validSpotlights.last?.sizePreset.spotlightDimAlpha ?? 0.52
            ctx.setFillColor(NSColor.black.withAlphaComponent(dimAlpha).cgColor)
            ctx.addPath(maskPath)
            ctx.fillPath(using: .evenOdd)

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.88).cgColor)
            ctx.setLineWidth(1.5)
            for sp in validSpotlights {
                let r = sp.normalizedRect
                let cr = min(8.0, min(r.width, r.height) * 0.25)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        for annotation in annotations {
            if annotation.tool == .spotlight { continue }
            ctx.saveGState()
            switch annotation.tool {
            case .rectangle:
                let rect = annotation.normalizedRect
                guard rect.width >= 1 || rect.height >= 1 else { break }
                ctx.setStrokeColor(annotation.cgColor)
                ctx.setLineWidth(annotation.lineWidth)
                ctx.setLineJoin(.round)
                ctx.stroke(rect)

            case .ellipse:
                let rect = annotation.normalizedRect
                guard rect.width >= 1 || rect.height >= 1 else { break }
                ctx.setStrokeColor(annotation.cgColor)
                ctx.setLineWidth(annotation.lineWidth)
                ctx.strokeEllipse(in: rect)

            case .line:
                ctx.setStrokeColor(annotation.cgColor)
                ctx.setLineWidth(annotation.lineWidth)
                ctx.setLineCap(.round)
                ctx.move(to: annotation.start)
                ctx.addLine(to: annotation.end)
                ctx.strokePath()

            case .spotlight:
                break

            case .arrow:
                drawArrow(
                    from: annotation.start,
                    to: annotation.end,
                    color: annotation.cgColor,
                    lineWidth: annotation.lineWidth,
                    in: ctx
                )

            case .pen:
                drawFreehand(
                    points: annotation.points,
                    color: annotation.cgColor,
                    lineWidth: annotation.lineWidth,
                    alpha: 1.0,
                    in: ctx
                )

            case .highlighter:
                drawFreehand(
                    points: annotation.points,
                    color: annotation.cgColor,
                    lineWidth: max(12.0, annotation.lineWidth * 4.5),
                    alpha: 0.36,
                    in: ctx
                )

            case .stepBadge:
                drawStepBadge(annotation: annotation, in: ctx)

            case .text:
                drawTextLabel(annotation: annotation, in: ctx)

            case .tag:
                drawCalloutTag(annotation: annotation, in: ctx)

            case .mosaic:
                drawRedaction(
                    annotation: annotation,
                    filterName: "CIPixellate",
                    backingImage: backingImage,
                    viewSize: viewSize,
                    logicalScale: annotation.sizePreset.redactLogicalScale,
                    cache: redactionCache,
                    in: ctx
                )

            case .blur:
                drawRedaction(
                    annotation: annotation,
                    filterName: "CIGaussianBlur",
                    backingImage: backingImage,
                    viewSize: viewSize,
                    logicalScale: annotation.sizePreset.redactLogicalScale,
                    cache: redactionCache,
                    in: ctx
                )
            }
            ctx.restoreGState()
        }
    }

    // MARK: - Arrow (head scales with lineWidth & clamps safely on short arrows)

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: CGColor,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let angle = atan2(dy, dx)
        let desiredHead = max(9.5, lineWidth * 4.8)
        let headLength = min(desiredHead, length * 0.65)
        let headAngle: CGFloat = .pi / 6.0

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * headLength * 0.72,
            y: end.y - sin(angle) * headLength * 0.72
        )

        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let p1 = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let p2 = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )
        ctx.move(to: end)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    // MARK: - Freehand

    private static func drawFreehand(
        points: [CGPoint],
        color: CGColor,
        lineWidth: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard let first = points.first else { return }
        ctx.setAlpha(alpha)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: first)
        if points.count == 1 {
            ctx.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
        } else {
            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                ctx.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()
    }

    // MARK: - Step Badge

    private static func drawStepBadge(annotation: CaptureAnnotation, in ctx: CGContext) {
        let swatch = annotation.swatch
        let fill = swatch.cgColor
        let ink = swatch.contrastingInkNSColor
        let border = swatch.luminance > 0.68 ? NSColor(hex: 0x1F2937).withAlphaComponent(0.35).cgColor : NSColor.white.cgColor
        let r = annotation.resolvedStepRadius
        let center = annotation.start

        let textCenter: CGPoint
        switch annotation.stepBadgeStyle {
        case .circle:
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(fill)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(border)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: rect)
            textCenter = center

        case .pinDrop:
            let circleCenter = CGPoint(x: center.x, y: center.y - r * 1.28)
            let path = CGMutablePath()
            path.move(to: center)
            path.addCurve(
                to: CGPoint(x: circleCenter.x - r, y: circleCenter.y),
                control1: CGPoint(x: center.x - r * 0.45, y: center.y - r * 0.45),
                control2: CGPoint(x: circleCenter.x - r, y: circleCenter.y + r * 0.52)
            )
            path.addArc(center: circleCenter, radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
            path.addCurve(
                to: center,
                control1: CGPoint(x: circleCenter.x + r, y: circleCenter.y + r * 0.52),
                control2: CGPoint(x: center.x + r * 0.45, y: center.y - r * 0.45)
            )
            path.closeSubpath()
            ctx.setFillColor(fill)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(border)
            ctx.setLineWidth(1.4)
            ctx.addPath(path)
            ctx.strokePath()
            textCenter = circleCenter
        }

        let fontSize = round(r * 0.98)
        let text = "\(annotation.stepNumber)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: ink
        ]
        let size = text.size(withAttributes: attrs)
        let drawPoint = CGPoint(
            x: textCenter.x - size.width * 0.5,
            y: textCenter.y - size.height * 0.5
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(at: drawPoint, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Text Label

    private static func drawTextLabel(annotation: CaptureAnnotation, in ctx: CGContext) {
        let trimmed = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let swatch = annotation.swatch
        let font = NSFont.systemFont(ofSize: annotation.resolvedFontSize, weight: .semibold)
        let text = trimmed as NSString
        var attrs: [NSAttributedString.Key: Any] = [.font: font]

        switch annotation.textStyle {
        case .plain:
            attrs[.foregroundColor] = swatch.nsColor

        case .capsule:
            attrs[.foregroundColor] = swatch.contrastingInkNSColor
            let bgRect = CaptureAnnotationLayout.textBounds(
                text: trimmed,
                origin: annotation.start,
                fontSize: annotation.resolvedFontSize,
                style: .capsule
            )
            ctx.setFillColor(swatch.cgColor)
            let path = CGPath(roundedRect: bgRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
            if swatch.luminance > 0.72 {
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.16).cgColor)
                ctx.setLineWidth(1.0)
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .outlined:
            let strokeColor: NSColor = swatch.luminance > 0.6 ? NSColor(hex: 0x111827) : NSColor.white
            attrs[.foregroundColor] = swatch.nsColor
            attrs[.strokeColor] = strokeColor
            attrs[.strokeWidth] = -3.0
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(at: annotation.start, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Lark-style Callout Tag (uses CaptureAnnotationLayout for 1:1 hitTest parity)

    private static func drawCalloutTag(annotation: CaptureAnnotation, in ctx: CGContext) {
        let trimmed = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let swatch = annotation.swatch
        let geom = CaptureAnnotationLayout.tagGeometry(
            text: trimmed,
            tip: annotation.start,
            baseFontSize: annotation.resolvedFontSize
        )
        let attrs: [NSAttributedString.Key: Any] = [
            .font: geom.font,
            .foregroundColor: swatch.contrastingInkNSColor
        ]

        let path = CGMutablePath()
        path.addRoundedRect(in: geom.pillRect, cornerWidth: geom.cornerRadius, cornerHeight: geom.cornerRadius)
        path.move(to: geom.tip)
        path.addLine(to: CGPoint(x: geom.pillRect.minX + 1.5, y: geom.tip.y - 5.5))
        path.addLine(to: CGPoint(x: geom.pillRect.minX + 1.5, y: geom.tip.y + 5.5))
        path.closeSubpath()

        ctx.setFillColor(swatch.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        if swatch.luminance > 0.72 {
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (trimmed as NSString).draw(at: geom.textOrigin, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Mosaic & Blur (session-cached, Retina-scaled, zero shimmer)

    private static func drawRedaction(
        annotation: CaptureAnnotation,
        filterName: String,
        backingImage: CGImage,
        viewSize: CGSize,
        logicalScale: CGFloat,
        cache: CaptureRedactionCache,
        in ctx: CGContext
    ) {
        guard let fullFiltered = cache.filteredImage(
            backingImage: backingImage,
            viewSize: viewSize,
            filterName: filterName,
            logicalScale: logicalScale
        ) else { return }

        if annotation.redactShape == .brush, !annotation.points.isEmpty {
            let diameter = annotation.resolvedBrushDiameter
            let strokePath = CGMutablePath()
            if let first = annotation.points.first {
                strokePath.move(to: first)
                if annotation.points.count == 1 {
                    strokePath.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
                } else {
                    for i in 1..<annotation.points.count {
                        let prev = annotation.points[i - 1]
                        let curr = annotation.points[i]
                        let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                        strokePath.addQuadCurve(to: mid, control: prev)
                    }
                    if let last = annotation.points.last {
                        strokePath.addLine(to: last)
                    }
                }
            }
            let outline = strokePath.copy(
                strokingWithWidth: diameter,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 2.0
            )
            ctx.saveGState()
            ctx.addPath(outline)
            ctx.clip()
            ctx.translateBy(x: 0, y: viewSize.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(fullFiltered, in: CGRect(origin: .zero, size: viewSize))
            ctx.restoreGState()
        } else {
            let rect = annotation.normalizedRect.intersection(CGRect(origin: .zero, size: viewSize))
            guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.translateBy(x: 0, y: viewSize.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(fullFiltered, in: CGRect(origin: .zero, size: viewSize))
            ctx.restoreGState()
        }
    }
}
