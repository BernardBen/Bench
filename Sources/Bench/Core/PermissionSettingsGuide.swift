import AppKit
import CoreGraphics
import Foundation
import QuartzCore

// MARK: - Docking geometry (pure, unit-testable)

enum PermissionSettingsDockGeometry {
    static let cardSize = NSSize(width: 468, height: 108)
    static let arrowSize = NSSize(width: 64, height: 56)

    static let minimumSettingsWidth: CGFloat = 480
    static let minimumSettingsHeight: CGFloat = 360

    static func dockOrigin(
        settingsQuartzBounds: CGRect,
        occludersAbove: [CGRect],
        barSize: NSSize = cardSize,
        primaryScreenHeight: CGFloat,
        kind: PermissionKind
    ) -> NSPoint? {
        guard primaryScreenHeight > 0,
              settingsQuartzBounds.width >= minimumSettingsWidth,
              settingsQuartzBounds.height >= minimumSettingsHeight else {
            return nil
        }

        let barX: CGFloat = settingsQuartzBounds.width >= 660
            ? (settingsQuartzBounds.maxX - barSize.width - 20)
            : (settingsQuartzBounds.midX - barSize.width * 0.5)

        let topQuartzY: CGFloat
        switch kind {
        case .screenRecording:
            topQuartzY = min(
                settingsQuartzBounds.maxY - barSize.height - 14,
                max(settingsQuartzBounds.minY + 340, settingsQuartzBounds.minY + 471)
            )
        case .accessibility, .notifications:
            topQuartzY = settingsQuartzBounds.maxY - barSize.height - 14
        }
        let dockQuartzRect = CGRect(x: barX, y: topQuartzY, width: barSize.width, height: barSize.height)
        if occludersAbove.contains(where: { !$0.intersection(dockQuartzRect).isNull }) {
            return nil
        }

        let appKitY = primaryScreenHeight - dockQuartzRect.maxY
        return NSPoint(x: round(barX), y: round(appKitY))
    }

    static func arrowOrigin(
        for cardOrigin: NSPoint,
        barSize: NSSize = cardSize,
        arrowSize: NSSize = arrowSize
    ) -> NSPoint {
        NSPoint(
            x: cardOrigin.x + 42 - arrowSize.width * 0.5,
            y: cardOrigin.y + barSize.height - 14
        )
    }

    static func quartzPoint(fromAppKit screenPoint: NSPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: screenPoint.x, y: primaryScreenHeight - screenPoint.y)
    }
}

// MARK: - Stale TCC cleanup

enum PermissionTCCResetter {
    static func shouldReset(
        kind: PermissionKind,
        isCurrentlyGranted: Bool,
        bundleID: String?,
        isUIInspection: Bool = RuntimeConfiguration.isUIInspection
    ) -> Bool {
        guard !isCurrentlyGranted,
              !isUIInspection,
              kind.tccServiceName != nil,
              let bundleID, !bundleID.isEmpty else {
            return false
        }
        return true
    }

    static func resetStaleEntryIfNeeded(
        for kind: PermissionKind,
        isCurrentlyGranted: Bool,
        bundleID: String? = Bundle.main.bundleIdentifier,
        completion: @escaping @MainActor () -> Void
    ) {
        guard shouldReset(kind: kind, isCurrentlyGranted: isCurrentlyGranted, bundleID: bundleID),
              let service = kind.tccServiceName,
              let bundleID else {
            Task { @MainActor in completion() }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, bundleID]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                // Best-effort cleanup; proceed to System Settings even if tccutil fails.
            }
            Task { @MainActor in completion() }
        }
    }
}

// MARK: - Animated arrow sticker

private final class PermissionGuideArrowView: NSView {
    private let glyphView = ArrowStickerGlyphView()
    private static let bounceKey = "bench.permissionGuide.arrowBounce"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        glyphView.frame = bounds
        glyphView.autoresizingMask = [.width, .height]
        addSubview(glyphView)
        startBounce()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func startBounce() {
        guard let targetLayer = glyphView.layer else { return }
        targetLayer.removeAnimation(forKey: Self.bounceKey)

        let translate = CABasicAnimation(keyPath: "transform.translation.y")
        translate.fromValue = 0.0
        translate.toValue = 6.5

        let stretch = CABasicAnimation(keyPath: "transform.scale.y")
        stretch.fromValue = 1.0
        stretch.toValue = 1.07

        let group = CAAnimationGroup()
        group.animations = [translate, stretch]
        group.duration = 0.82
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        targetLayer.add(group, forKey: Self.bounceKey)
    }
}

private final class ArrowStickerGlyphView: NSView {
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let cx = bounds.midX
        let bottomY: CGFloat = 10
        let wingY: CGFloat = 24.5
        let tipY: CGFloat = 39.5
        let halfShaft: CGFloat = 5.2
        let halfWing: CGFloat = 12.6

        let vertices: [(CGPoint, CGFloat)] = [
            (CGPoint(x: cx, y: tipY), 2.6),
            (CGPoint(x: cx - halfWing, y: wingY), 2.3),
            (CGPoint(x: cx - halfShaft, y: wingY), 1.0),
            (CGPoint(x: cx - halfShaft, y: bottomY), 2.4),
            (CGPoint(x: cx + halfShaft, y: bottomY), 2.4),
            (CGPoint(x: cx + halfShaft, y: wingY), 1.0),
            (CGPoint(x: cx + halfWing, y: wingY), 2.3)
        ]

        let path = CGMutablePath()
        let count = vertices.count
        let start = CGPoint(
            x: (vertices[count - 1].0.x + vertices[0].0.x) * 0.5,
            y: (vertices[count - 1].0.y + vertices[0].0.y) * 0.5
        )
        path.move(to: start)
        for index in 0..<count {
            let current = vertices[index].0
            let next = vertices[(index + 1) % count].0
            path.addArc(tangent1End: current, tangent2End: next, radius: vertices[index].1)
        }
        path.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2.0),
            blur: 5.5,
            color: NSColor.black.withAlphaComponent(0.30).cgColor
        )
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(5.6)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let colors = [
            NSColor(srgbRed: 0.14, green: 0.58, blue: 1.0, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.0, green: 0.44, blue: 0.96, alpha: 1.0).cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: cx, y: tipY),
                end: CGPoint(x: cx, y: bottomY),
                options: []
            )
        }
        ctx.restoreGState()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

// MARK: - Draggable app card row

private final class PermissionDraggableAppRow: NSView, NSDraggingSource {
    var onDragStateChanged: ((Bool) -> Void)?
    var onDropped: ((NSPoint) -> Void)?

    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var isPressing = false { didSet { if oldValue != isPressing { needsDisplay = true } } }
    private var isDragging = false { didSet { if oldValue != isDragging { needsDisplay = true } } }
    private var mouseDownEvent: NSEvent?

    private var appDisplayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Bench"
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let contextMenu = NSMenu()
        let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(revealBundleInFinder), keyEquivalent: "")
        revealItem.target = self
        contextMenu.addItem(revealItem)
        self.menu = contextMenu
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    @objc private func revealBundleInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func cursorUpdate(with event: NSEvent) {
        (isPressing ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressing = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        isPressing = true
        mouseDownEvent = event
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        isPressing = false
        mouseDownEvent = nil
        if isHovered { NSCursor.openHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startEvent = mouseDownEvent else { return }
        let startPoint = convert(startEvent.locationInWindow, from: nil)
        let currentPoint = convert(event.locationInWindow, from: nil)
        guard hypot(currentPoint.x - startPoint.x, currentPoint.y - startPoint.y) >= 2.0 else { return }

        mouseDownEvent = nil
        let draggingItem = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let snapshotSize = NSSize(width: 172, height: 42)
        let snapshot = makeDragSnapshot(size: snapshotSize)
        let dragOrigin = NSPoint(
            x: max(0, min(bounds.width - snapshotSize.width, currentPoint.x - 42)),
            y: currentPoint.y - snapshotSize.height * 0.5
        )
        draggingItem.setDraggingFrame(NSRect(origin: dragOrigin, size: snapshotSize), contents: snapshot)

        isDragging = true
        onDragStateChanged?(true)
        let session = beginDraggingSession(with: [draggingItem], event: startEvent, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isPressing = false
        isDragging = false
        onDragStateChanged?(false)
        if !operation.isEmpty {
            onDropped?(screenPoint)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let boxRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: boxRect, xRadius: 8, yRadius: 8)

        if isDragging {
            NSColor.labelColor.withAlphaComponent(isDark ? 0.03 : 0.025).setFill()
            path.fill()
            let dashed = NSBezierPath(roundedRect: boxRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            dashed.setLineDash([5, 3.5], count: 2, phase: 0)
            dashed.lineWidth = 1.0
            NSColor.separatorColor.setStroke()
            dashed.stroke()

            let placeholder = "拖到上方权限列表中松手" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor
            ]
            let size = placeholder.size(withAttributes: attrs)
            placeholder.draw(
                at: NSPoint(x: round((bounds.width - size.width) * 0.5), y: round((bounds.height - size.height) * 0.5)),
                withAttributes: attrs
            )
            return
        }

        if isDark {
            NSColor.white.withAlphaComponent(isHovered ? 0.12 : 0.08).setFill()
        } else {
            NSColor.white.withAlphaComponent(isHovered ? 1.0 : 0.90).setFill()
        }
        path.fill()

        let stroke: NSColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.70)
            : (isDark
                ? NSColor.white.withAlphaComponent(0.13)
                : NSColor(srgbRed: 0.86, green: 0.855, blue: 0.88, alpha: 1.0))
        stroke.setStroke()
        path.lineWidth = 1.0
        path.stroke()

        let iconSide: CGFloat = 32
        let iconRect = NSRect(x: 10, y: round((bounds.height - iconSide) * 0.5), width: iconSide, height: iconSide)
        appIcon(size: iconRect.size).draw(in: iconRect)

        let name = appDisplayName as NSString
        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let nameSize = name.size(withAttributes: nameAttrs)
        name.draw(
            at: NSPoint(x: iconRect.maxX + 10, y: round((bounds.height - nameSize.height) * 0.5)),
            withAttributes: nameAttrs
        )

        let hint = "按住拖入上方" as NSString
        let hintColor = isHovered ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: hintColor
        ]
        let hintSize = hint.size(withAttributes: hintAttrs)
        let gripX = bounds.width - 18
        hint.draw(
            at: NSPoint(x: gripX - hintSize.width - 8, y: round((bounds.height - hintSize.height) * 0.5)),
            withAttributes: hintAttrs
        )

        hintColor.withAlphaComponent(0.65).setFill()
        let baseY = bounds.midY - 5
        for row in 0..<3 {
            for col in 0..<2 {
                let dot = NSRect(x: gripX + CGFloat(col) * 4, y: baseY + CGFloat(row) * 4.2, width: 2, height: 2)
                NSBezierPath(ovalIn: dot).fill()
            }
        }
    }

    private func makeDragSnapshot(size: NSSize) -> NSImage {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        let rounded = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        (isDark
            ? NSColor(srgbRed: 0.20, green: 0.21, blue: 0.24, alpha: 0.96)
            : NSColor(white: 1.0, alpha: 0.97)).setFill()
        rounded.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
        rounded.lineWidth = 1.2
        rounded.stroke()

        appIcon(size: NSSize(width: 28, height: 28)).draw(
            in: NSRect(x: 9, y: (size.height - 28) * 0.5, width: 28, height: 28)
        )
        let label = appDisplayName as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: isDark ? NSColor.white : NSColor.black
        ]
        let textSize = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: 45, y: (size.height - textSize.height) * 0.5), withAttributes: attrs)
        image.unlockFocus()
        return image
    }

    private func appIcon(size: NSSize) -> NSImage {
        let icon = (NSApp.applicationIconImage?.copy() as? NSImage)
            ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = size
        return icon
    }
}

// MARK: - Circle icon button & card chrome

private final class DockCircleButton: NSView {
    var onClick: (() -> Void)?

    private let symbolName: String
    private let showRestingFill: Bool
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var isPressed = false { didSet { if oldValue != isPressed { needsDisplay = true } } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(symbolName: String, showRestingFill: Bool, toolTip: String) {
        self.symbolName = symbolName
        self.showRestingFill = showRestingFill
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.toolTip = toolTip
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fillAlpha: CGFloat
        if isPressed {
            fillAlpha = isDark ? 0.22 : 0.14
        } else if isHovered {
            fillAlpha = isDark ? 0.14 : 0.08
        } else if showRestingFill {
            fillAlpha = isDark ? 0.09 : 0.055
        } else {
            fillAlpha = 0
        }

        if fillAlpha > 0 {
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            (isDark ? NSColor.white : NSColor.black).withAlphaComponent(fillAlpha).setFill()
            circle.fill()
        }

        let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config) {
            let tint = isHovered ? NSColor.labelColor : NSColor.secondaryLabelColor
            let tinted = image.tinted(with: tint)
            let size = tinted.size
            tinted.draw(in: NSRect(
                x: round((bounds.width - size.width) * 0.5),
                y: round((bounds.height - size.height) * 0.5),
                width: size.width,
                height: size.height
            ))
        }
    }
}

private extension NSImage {
    func tinted(with color: NSColor) -> NSImage {
        let copy = self.copy() as! NSImage
        copy.isTemplate = false
        copy.lockFocus()
        color.set()
        NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
        copy.unlockFocus()
        return copy
    }
}

private final class DockCardBorderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13)
        let stroke = isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor(srgbRed: 0.84, green: 0.84, blue: 0.87, alpha: 0.95)
        stroke.setStroke()
        path.lineWidth = 1.0
        path.stroke()
    }
}

private final class PermissionSettingsDockCard: NSView {
    var onBackClicked: (() -> Void)? { didSet { backButton.onClick = onBackClicked } }
    var onCloseClicked: (() -> Void)? { didSet { closeButton.onClick = onCloseClicked } }
    var onDragStateChanged: ((Bool) -> Void)? { didSet { appRow.onDragStateChanged = onDragStateChanged } }
    var onAppDropped: ((NSPoint) -> Void)? { didSet { appRow.onDropped = onAppDropped } }

    private let effectView = NSVisualEffectView()
    private let borderView = DockCardBorderView()
    private let backButton = DockCircleButton(symbolName: "chevron.left", showRestingFill: true, toolTip: "返回 Bench 权限页")
    private let closeButton = DockCircleButton(symbolName: "xmark", showRestingFill: false, toolTip: "关闭提示")
    private let promptLabel = NSTextField(labelWithAttributedString: NSAttributedString())
    private let appRow = PermissionDraggableAppRow(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 13
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        addSubview(effectView)

        borderView.frame = bounds
        borderView.autoresizingMask = [.width, .height]
        addSubview(borderView)

        promptLabel.translatesAutoresizingMaskIntoConstraints = false
        promptLabel.lineBreakMode = .byTruncatingTail

        effectView.addSubview(backButton)
        effectView.addSubview(promptLabel)
        effectView.addSubview(closeButton)
        effectView.addSubview(appRow)

        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 16),
            backButton.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 13),
            backButton.widthAnchor.constraint(equalToConstant: 24),
            backButton.heightAnchor.constraint(equalToConstant: 24),

            promptLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 10),
            promptLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            promptLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),

            closeButton.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -13),
            closeButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22),

            appRow.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 16),
            appRow.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -16),
            appRow.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -14),
            appRow.heightAnchor.constraint(equalToConstant: 44)
        ])

        update(for: .accessibility)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func update(for kind: PermissionKind) {
        let regular: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let bold: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let text = NSMutableAttributedString(string: "拖入上方列表开启 ", attributes: regular)
        text.append(NSAttributedString(string: kind.title, attributes: bold))
        text.append(NSAttributedString(string: "（已自动清理旧记录，直接拖入即可）", attributes: regular))
        promptLabel.attributedStringValue = text
        promptLabel.toolTip = text.string
    }
}

// MARK: - Guide controller

@MainActor
final class PermissionSettingsGuideController {
    static let shared = PermissionSettingsGuideController()

    private(set) var activeKind: PermissionKind?
    var isVisible: Bool { cardPanel?.isVisible == true }

    private var cardPanel: NSPanel?
    private var arrowPanel: NSPanel?
    private var cardView: PermissionSettingsDockCard?
    private var arrowView: PermissionGuideArrowView?
    private var trackTimer: Timer?
    private var settingsTerminateObserver: NSObjectProtocol?
    private var pollTickCount = 0
    private var manuallyDismissed = false

    func begin(for kind: PermissionKind) {
        guard kind.supportsSettingsDragGuide, !RuntimeConfiguration.isUIInspection else { return }

        activeKind = kind
        manuallyDismissed = false
        pollTickCount = 0
        ensurePanels()
        cardView?.update(for: kind)
        syncPosition()

        if settingsTerminateObserver == nil {
            settingsTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == "com.apple.systempreferences" else { return }
                Task { @MainActor [weak self] in self?.stop() }
            }
        }

        guard trackTimer == nil else { return }
        let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleTrackTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackTimer = timer
    }

    func stop() {
        trackTimer?.invalidate()
        trackTimer = nil
        if let settingsTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(settingsTerminateObserver)
            self.settingsTerminateObserver = nil
        }
        activeKind = nil
        hidePanels()
    }

    private func handleTrackTick() {
        syncPosition()
        pollTickCount += 1
        if pollTickCount % 6 == 0, let kind = activeKind {
            let granted = (kind == .accessibility && AXIsProcessTrusted())
                || (kind == .screenRecording && CGPreflightScreenCaptureAccess())
            if granted {
                stop()
                PermissionCenter.shared.recheck()
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(
                        text: "\(kind.title)已授权",
                        icon: "checkmark.circle.fill",
                        tint: BenchTheme.mouse
                    )
                )
            }
        }
    }

    private func ensurePanels() {
        guard cardPanel == nil else { return }

        let size = PermissionSettingsDockGeometry.cardSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        let card = PermissionSettingsDockCard(frame: NSRect(origin: .zero, size: size))
        card.onBackClicked = { [weak self] in
            self?.manuallyDismissed = true
            self?.stop()
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .benchShowMain, object: nil)
        }
        card.onCloseClicked = { [weak self] in
            self?.manuallyDismissed = true
            self?.stop()
        }
        card.onDragStateChanged = { [weak self] dragging in
            self?.arrowPanel?.animator().alphaValue = dragging ? 0.0 : 1.0
        }
        card.onAppDropped = { screenPoint in
            guard Self.systemSettingsContains(screenPoint: screenPoint) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                PermissionCenter.shared.recheck()
            }
        }
        panel.contentView = card

        let arrowSize = PermissionSettingsDockGeometry.arrowSize
        let arrowHost = NSPanel(
            contentRect: NSRect(origin: .zero, size: arrowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        arrowHost.level = .floating
        arrowHost.isFloatingPanel = true
        arrowHost.hidesOnDeactivate = false
        arrowHost.isReleasedWhenClosed = false
        arrowHost.isOpaque = false
        arrowHost.backgroundColor = .clear
        arrowHost.hasShadow = false
        arrowHost.ignoresMouseEvents = true

        let arrow = PermissionGuideArrowView(frame: NSRect(origin: .zero, size: arrowSize))
        arrowHost.contentView = arrow

        self.cardPanel = panel
        self.arrowPanel = arrowHost
        self.cardView = card
        self.arrowView = arrow
    }

    private func hidePanels() {
        if let panel = cardPanel, let arrowHost = arrowPanel,
           panel.childWindows?.contains(arrowHost) == true {
            panel.removeChildWindow(arrowHost)
        }
        arrowPanel?.orderOut(nil)
        cardPanel?.orderOut(nil)
    }

    private func syncPosition() {
        guard !manuallyDismissed,
              let kind = activeKind,
              let panel = cardPanel,
              let arrowHost = arrowPanel else { return }

        guard let origin = locateSystemSettingsDockOrigin(barSize: panel.frame.size, kind: kind) else {
            hidePanels()
            return
        }

        let arrowOrigin = PermissionSettingsDockGeometry.arrowOrigin(
            for: origin,
            barSize: panel.frame.size,
            arrowSize: arrowHost.frame.size
        )

        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
            arrowHost.setFrameOrigin(arrowOrigin)
        }

        if !panel.isVisible {
            arrowHost.setFrameOrigin(arrowOrigin)
            panel.orderFrontRegardless()
            if panel.childWindows?.contains(arrowHost) != true {
                panel.addChildWindow(arrowHost, ordered: .above)
            }
            arrowView?.startBounce()
        }
    }

    private static func systemSettingsContains(screenPoint: NSPoint) -> Bool {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return false }
        let quartzPoint = PermissionSettingsDockGeometry.quartzPoint(
            fromAppKit: screenPoint,
            primaryScreenHeight: primaryHeight
        )
        let pids = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map(\.processIdentifier)
        guard !pids.isEmpty else { return false }

        let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        for entry in windowList where (entry[kCGWindowLayer as String] as? Int ?? -1) == 0 {
            guard let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.contains(quartzPoint) else { continue }
            return (entry[kCGWindowOwnerPID as String] as? pid_t).map(pids.contains) ?? false
        }
        return false
    }

    private func locateSystemSettingsDockOrigin(barSize: NSSize, kind: PermissionKind) -> NSPoint? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return nil }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let settingsPIDs = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map(\.processIdentifier)
        let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        var occludersAbove: [CGRect] = []
        for entry in windowList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != selfPID,
                  (entry[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width >= 200,
                  bounds.height >= 150 else { continue }

            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let isSystemSettings = settingsPIDs.contains(pid)
                || owner == "系统设置"
                || owner == "System Settings"
                || owner == "System Preferences"

            if isSystemSettings,
               bounds.width >= PermissionSettingsDockGeometry.minimumSettingsWidth,
               bounds.height >= PermissionSettingsDockGeometry.minimumSettingsHeight {
                return PermissionSettingsDockGeometry.dockOrigin(
                    settingsQuartzBounds: bounds,
                    occludersAbove: occludersAbove,
                    barSize: barSize,
                    primaryScreenHeight: primaryHeight,
                    kind: kind
                )
            }
            occludersAbove.append(bounds)
        }
        return nil
    }
}
