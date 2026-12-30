import AppKit
import CoreGraphics
import Foundation

// MARK: - Annotation tool & style enums

enum CaptureTool: String, CaseIterable, Identifiable, Sendable {
    case rectangle
    case ellipse
    case arrow
    case line
    case spotlight
    case pen
    case highlighter
    case stepBadge
    case text
    case tag
    case mosaic
    case blur

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .spotlight: return "聚光灯"
        case .pen: return "画笔"
        case .highlighter: return "荧光笔"
        case .stepBadge: return "序号"
        case .text: return "文字"
        case .tag: return "标签"
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .spotlight: return "sun.max"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .stepBadge: return "1.circle"
        case .text: return "textformat"
        case .tag: return "tag"
        case .mosaic: return "squareshape.split.3x3"
        case .blur: return "drop.halffull"
        }
    }

    var isFreehand: Bool {
        self == .pen || self == .highlighter
    }
}

/// Explicit 3-tier size preset driving stroke width, font size, step badge radius,
/// and mosaic brush diameter cleanly without magic threshold switches.
enum CaptureSizePreset: Int, CaseIterable, Equatable, Sendable {
    case small = 0
    case medium = 1
    case large = 2

    var strokeWidth: CGFloat {
        switch self {
        case .small: return 2.0
        case .medium: return 3.5
        case .large: return 6.0
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 20
        case .large: return 28
        }
    }

    var stepRadius: CGFloat {
        switch self {
        case .small: return 10.5
        case .medium: return 14.0
        case .large: return 18.5
        }
    }

    var brushDiameter: CGFloat {
        switch self {
        case .small: return 16
        case .medium: return 28
        case .large: return 46
        }
    }

    var redactLogicalScale: CGFloat {
        switch self {
        case .small: return 8.0
        case .medium: return 12.0
        case .large: return 18.0
        }
    }

    var spotlightDimAlpha: CGFloat {
        switch self {
        case .small: return 0.36
        case .medium: return 0.52
        case .large: return 0.68
        }
    }

    func label(for tool: CaptureTool) -> String {
        if tool == .spotlight {
            switch self {
            case .small: return "浅"
            case .medium: return "中"
            case .large: return "深"
            }
        }
        let useSizeWords = (tool == .mosaic || tool == .blur || tool == .stepBadge || tool == .text || tool == .tag)
        switch self {
        case .small: return useSizeWords ? "小" : "细"
        case .medium: return "中"
        case .large: return useSizeWords ? "大" : "粗"
        }
    }

    static func nearest(to lineWidth: CGFloat) -> CaptureSizePreset {
        if lineWidth <= 2.6 { return .small }
        if lineWidth <= 4.7 { return .medium }
        return .large
    }
}

enum CaptureStepBadgeStyle: String, CaseIterable, Equatable, Sendable {
    case circle
    case pinDrop

    var title: String {
        switch self {
        case .circle: return "圆点"
        case .pinDrop: return "水滴"
        }
    }
}

enum CaptureTextStyle: String, CaseIterable, Equatable, Sendable {
    case plain
    case capsule
    case outlined

    var title: String {
        switch self {
        case .plain: return "无底色"
        case .capsule: return "胶囊底"
        case .outlined: return "轻描边"
        }
    }
}

enum CaptureRedactShape: String, CaseIterable, Equatable, Sendable {
    case brush
    case rect

    var title: String {
        switch self {
        case .brush: return "涂抹"
        case .rect: return "框选"
        }
    }
}

struct CaptureColorSwatch: Equatable, Sendable {
    let hex: UInt32
    let name: String

    var cgColor: CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    var luminance: Double {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    var contrastingInkNSColor: NSColor {
        luminance > 0.68 ? NSColor(hex: 0x1F2937) : NSColor.white
    }

    static let presets: [CaptureColorSwatch] = [
        CaptureColorSwatch(hex: 0xEF4444, name: "红"),
        CaptureColorSwatch(hex: 0xF59E0B, name: "橙"),
        CaptureColorSwatch(hex: 0x10B981, name: "绿"),
        CaptureColorSwatch(hex: 0x3B82F6, name: "蓝"),
        CaptureColorSwatch(hex: 0x1F2937, name: "黑"),
        CaptureColorSwatch(hex: 0xFFFFFF, name: "白")
    ]
}

// MARK: - Shared annotation layout geometry (used identically by hitTest & Renderer)

enum CaptureAnnotationLayout {
    struct TagGeometry {
        let tip: CGPoint
        let pillRect: CGRect
        let textOrigin: CGPoint
        let font: NSFont
        let cornerRadius: CGFloat
        var fullBounds: CGRect {
            CGRect(x: tip.x, y: pillRect.minY, width: pillRect.maxX - tip.x, height: pillRect.height)
        }
    }

    static func stepBadgeBounds(center: CGPoint, radius r: CGFloat, style: CaptureStepBadgeStyle) -> CGRect {
        switch style {
        case .circle:
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        case .pinDrop:
            // Circle center sits at center.y - 1.28r, so top edge is center.y - 2.28r
            return CGRect(x: center.x - r, y: center.y - r * 2.30, width: r * 2, height: r * 2.34)
        }
    }

    static func textBounds(text: String, origin: CGPoint, fontSize: CGFloat, style: CaptureTextStyle) -> CGRect {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let sz = (trimmed as NSString).size(withAttributes: [.font: font])
        let padX: CGFloat = (style == .capsule) ? 8 : 4
        let padY: CGFloat = (style == .capsule) ? 4 : 2
        return CGRect(
            x: origin.x - padX,
            y: origin.y - padY,
            width: max(24, sz.width + padX * 2),
            height: max(20, sz.height + padY * 2)
        )
    }

    static func tagGeometry(text: String, tip: CGPoint, baseFontSize: CGFloat) -> TagGeometry {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fontSize = max(12, baseFontSize * 0.72)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textSize = (trimmed as NSString).size(withAttributes: [.font: font])
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let tailW: CGFloat = 8
        let pillW = max(32, textSize.width + padX * 2)
        let pillH = max(24, textSize.height + padY * 2)
        let pillRect = CGRect(x: tip.x + tailW, y: tip.y - pillH * 0.5, width: pillW, height: pillH)
        let textOrigin = CGPoint(x: pillRect.minX + padX, y: pillRect.minY + (pillH - textSize.height) * 0.5)
        return TagGeometry(
            tip: tip,
            pillRect: pillRect,
            textOrigin: textOrigin,
            font: font,
            cornerRadius: min(7, pillH * 0.35)
        )
    }
}

// MARK: - Annotation element & CoW undo/redo document

struct CaptureAnnotation: Identifiable, Equatable, Sendable {
    let id: UUID
    var tool: CaptureTool
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint]
    var colorHex: UInt32
    var lineWidth: CGFloat
    var text: String
    var stepNumber: Int
    var stepBadgeStyle: CaptureStepBadgeStyle
    var textStyle: CaptureTextStyle
    var redactShape: CaptureRedactShape

    init(
        id: UUID = UUID(),
        tool: CaptureTool,
        start: CGPoint,
        end: CGPoint? = nil,
        points: [CGPoint] = [],
        colorHex: UInt32 = CaptureColorSwatch.presets[0].hex,
        lineWidth: CGFloat = CaptureSizePreset.medium.strokeWidth,
        text: String = "",
        stepNumber: Int = 1,
        stepBadgeStyle: CaptureStepBadgeStyle = .circle,
        textStyle: CaptureTextStyle = .plain,
        redactShape: CaptureRedactShape = .rect
    ) {
        self.id = id
        self.tool = tool
        self.start = start
        self.end = end ?? start
        self.points = points
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.text = text
        self.stepNumber = stepNumber
        self.stepBadgeStyle = stepBadgeStyle
        self.textStyle = textStyle
        self.redactShape = redactShape
    }

    var sizePreset: CaptureSizePreset {
        CaptureSizePreset.nearest(to: lineWidth)
    }

    var normalizedRect: CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    var cgColor: CGColor { swatch.cgColor }
    var swatch: CaptureColorSwatch { CaptureColorSwatch(hex: colorHex, name: "") }

    var resolvedFontSize: CGFloat { sizePreset.fontSize }
    var resolvedStepRadius: CGFloat { sizePreset.stepRadius }
    var resolvedBrushDiameter: CGFloat { sizePreset.brushDiameter }

    var isEditableShape: Bool {
        switch tool {
        case .rectangle, .ellipse, .arrow, .line, .spotlight, .stepBadge, .text, .tag:
            return true
        case .pen, .highlighter, .mosaic, .blur:
            return false
        }
    }

    var interactiveBounds: CGRect {
        switch tool {
        case .rectangle, .ellipse, .arrow, .line, .spotlight:
            return normalizedRect
        case .stepBadge:
            return CaptureAnnotationLayout.stepBadgeBounds(center: start, radius: resolvedStepRadius, style: stepBadgeStyle)
        case .text:
            return CaptureAnnotationLayout.textBounds(text: text, origin: start, fontSize: resolvedFontSize, style: textStyle)
        case .tag:
            return CaptureAnnotationLayout.tagGeometry(text: text, tip: start, baseFontSize: resolvedFontSize).fullBounds
        case .pen, .highlighter, .mosaic, .blur:
            guard let first = points.first else { return normalizedRect }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    func hitTest(point: CGPoint, tolerance: CGFloat = 8.0) -> Bool {
        switch tool {
        case .rectangle, .spotlight:
            let r = normalizedRect
            let outer = r.insetBy(dx: -tolerance, dy: -tolerance)
            let inner = r.insetBy(dx: tolerance, dy: tolerance)
            return outer.contains(point) && (inner.isNull || !inner.contains(point))

        case .ellipse:
            // Independent outer/inner axis radii prevent wide ellipses from exploding hit-zones.
            let r = normalizedRect
            guard r.width >= 4, r.height >= 4 else { return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
            let dx = point.x - r.midX
            let dy = point.y - r.midY
            let outerRx = r.width * 0.5 + tolerance
            let outerRy = r.height * 0.5 + tolerance
            let insideOuter = (dx * dx) / (outerRx * outerRx) + (dy * dy) / (outerRy * outerRy) <= 1.0
            guard insideOuter else { return false }
            let innerRx = r.width * 0.5 - tolerance
            let innerRy = r.height * 0.5 - tolerance
            if innerRx <= 1 || innerRy <= 1 { return true }
            let insideInner = (dx * dx) / (innerRx * innerRx) + (dy * dy) / (innerRy * innerRy) < 1.0
            return !insideInner

        case .arrow, .line:
            return Self.distanceToSegment(point: point, a: start, b: end) <= max(tolerance, lineWidth + 5)

        case .stepBadge, .text, .tag:
            return interactiveBounds.insetBy(dx: -4, dy: -4).contains(point)

        case .pen, .highlighter, .mosaic, .blur:
            return false
        }
    }

    mutating func translate(dx: CGFloat, dy: CGFloat, clampedWithin bounds: CGRect? = nil) {
        var appliedDX = dx
        var appliedDY = dy
        if let bounds {
            let current = interactiveBounds
            if current.minX + appliedDX < bounds.minX { appliedDX = bounds.minX - current.minX }
            if current.maxX + appliedDX > bounds.maxX { appliedDX = bounds.maxX - current.maxX }
            if current.minY + appliedDY < bounds.minY { appliedDY = bounds.minY - current.minY }
            if current.maxY + appliedDY > bounds.maxY { appliedDY = bounds.maxY - current.maxY }
        }
        start.x += appliedDX
        start.y += appliedDY
        end.x += appliedDX
        end.y += appliedDY
        for i in points.indices {
            points[i].x += appliedDX
            points[i].y += appliedDY
        }
    }

    private static func distanceToSegment(point p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        if lenSq < 0.001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let proj = CGPoint(x: a.x + t * vx, y: a.y + t * vy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

struct CaptureAnnotationDocument: Equatable, Sendable {
    private(set) var items: [CaptureAnnotation] = []
    private var undoStack: [[CaptureAnnotation]] = []
    private var redoStack: [[CaptureAnnotation]] = []
    let maxHistorySteps: Int

    init(maxHistorySteps: Int = 60) {
        self.maxHistorySteps = max(1, maxHistorySteps)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var nextStepNumber: Int {
        let maxExisting = items
            .filter { $0.tool == .stepBadge }
            .map(\.stepNumber)
            .max() ?? 0
        return maxExisting + 1
    }

    mutating func commit(_ annotation: CaptureAnnotation) {
        pushUndoSnapshot()
        items.append(annotation)
    }

    mutating func commitBatch(_ annotations: [CaptureAnnotation]) {
        guard !annotations.isEmpty else { return }
        pushUndoSnapshot()
        items.append(contentsOf: annotations)
    }

    mutating func pushCheckpoint() {
        pushUndoSnapshot()
    }

    mutating func update(at index: Int, recordUndo: Bool = true, _ transform: (inout CaptureAnnotation) -> Void) {
        guard items.indices.contains(index) else { return }
        if recordUndo { pushUndoSnapshot() }
        transform(&items[index])
    }

    mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        pushUndoSnapshot()
        items.remove(at: index)
    }

    mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        return true
    }

    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        return true
    }

    mutating func clear() {
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        items.removeAll()
    }

    /// Hard reset used when discarding a selection (prevents ⌘Z from resurrecting stale items).
    mutating func reset() {
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func pushUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > maxHistorySteps {
            undoStack.removeFirst(undoStack.count - maxHistorySteps)
        }
        redoStack.removeAll()
    }
}
