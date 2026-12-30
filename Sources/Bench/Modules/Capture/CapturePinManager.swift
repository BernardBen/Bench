import AppKit
import CoreGraphics
import Foundation
import VisionKit

// MARK: - Pin window view with on-demand Live Text & ⌘-drag PNG export

@MainActor
private final class CapturePinContentView: NSView, NSDraggingSource {
    private(set) var cgImage: CGImage
    let scaleFactor: CGFloat

    var onRequestCopy: ((CGImage) -> Void)?
    var onRequestOCR: ((CGImage) -> Void)?
    var onRequestTranslate: ((CGImage) -> Void)?
    var onRequestSave: ((CGImage) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var onResetScale: (() -> Void)?
    var onRequestClose: (() -> Void)?

    private static let sharedAnalyzer = ImageAnalyzer()

    private let imageView = NSImageView()
    private var nsImage: NSImage
    private let liveTextOverlay = ImageAnalysisOverlayView()
    private let hoverBar = NSVisualEffectView()
    private var liveTextButton: CaptureHoverButton?
    private var annotateButton: CaptureHoverButton?
    private var annotationOverlay: CapturePinAnnotationOverlay?
    private var liveTextInteractive = false
    private var hasAnalyzedLiveText = false
    private var isMouseInside = false
    private var analysisTask: Task<Void, Never>?
    private var dragStartEvent: NSEvent?
    private var lastStagedDragURL: URL?

    var isAnnotating: Bool { annotationOverlay != nil }

    init(frame frameRect: NSRect, cgImage: CGImage, scaleFactor: CGFloat) {
        self.cgImage = cgImage
        self.scaleFactor = max(1.0, scaleFactor)
        self.nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / self.scaleFactor,
                         height: CGFloat(cgImage.height) / self.scaleFactor)
        )
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.borderColor = CaptureHUDStyle.accentColor.withAlphaComponent(0.55).cgColor

        imageView.image = nsImage
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        if ImageAnalyzer.isSupported {
            liveTextOverlay.frame = bounds
            liveTextOverlay.autoresizingMask = [.width, .height]
            liveTextOverlay.preferredInteractionTypes = [.textSelection, .dataDetectors]
            liveTextOverlay.trackingImageView = imageView
            liveTextOverlay.isHidden = true
            addSubview(liveTextOverlay)
        }

        buildHoverBar()

        let contextMenu = NSMenu()
        contextMenu.addItem(makeItem("复制图片", action: #selector(handleCopy)))
        contextMenu.addItem(makeItem("标注编辑…", action: #selector(handleToggleAnnotate)))
        contextMenu.addItem(makeItem("图上选字（切换）", action: #selector(handleToggleLiveText)))
        contextMenu.addItem(makeItem("识别文字 (OCR)", action: #selector(handleOCR)))
        contextMenu.addItem(makeItem("保存图片…", action: #selector(handleSave)))
        contextMenu.addItem(.separator())
        contextMenu.addItem(makeItem("开启鼠标穿透（从菜单栏恢复）", action: #selector(handleClickThrough)))
        contextMenu.addItem(makeItem("还原 100%", action: #selector(handleResetScale)))
        contextMenu.addItem(.separator())
        contextMenu.addItem(makeItem("关闭贴图 (Esc)", action: #selector(handleClose)))
        self.menu = contextMenu
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    deinit {
        analysisTask?.cancel()
    }

    private func buildHoverBar() {
        CaptureHUDStyle.apply(to: hoverBar, radius: 8, blendingMode: .withinWindow)
        hoverBar.alphaValue = 0
        hoverBar.isHidden = true
        hoverBar.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        hoverBar.addSubview(stack)

        let buttons: [(String, String, Selector, String?)] = [
            ("doc.on.doc", "复制图片", #selector(handleCopy), nil),
            ("pencil.tip.crop.circle", "标注编辑", #selector(handleToggleAnnotate), "annotate"),
            ("character.cursor.ibeam", "切换图上选字", #selector(handleToggleLiveText), "liveText"),
            ("text.viewfinder", "识别文字", #selector(handleOCR), nil),
            ("hand.point.up.left", "鼠标穿透（菜单栏可恢复）", #selector(handleClickThrough), nil),
            ("xmark", "关闭贴图 (Esc)", #selector(handleClose), "danger")
        ]
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        for (symbol, tip, action, role) in buttons {
            let isDanger = (role == "danger")
            let btn = CaptureHoverButton()
            btn.title = ""
            btn.toolTip = tip
            btn.target = self
            btn.action = action
            btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(cfg)
            btn.contentTintColor = isDanger ? CaptureHUDStyle.dangerInk : CaptureHUDStyle.primaryInk
            btn.hoverFillColor = isDanger ? CaptureHUDStyle.dangerHoverFill : CaptureHUDStyle.hoverFill
            btn.layer?.cornerRadius = 5
            btn.layer?.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 22),
                btn.heightAnchor.constraint(equalToConstant: 22)
            ])
            if role == "liveText" { liveTextButton = btn }
            if role == "annotate" { annotateButton = btn }
            stack.addArrangedSubview(btn)
        }

        addSubview(hoverBar)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: hoverBar.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: hoverBar.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: hoverBar.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: hoverBar.bottomAnchor, constant: -2),
            hoverBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            hoverBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
    }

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

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        guard bounds.width >= 120, bounds.height >= 40 else { return }
        hoverBar.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            hoverBar.animator().alphaValue = 1.0
        }
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            hoverBar.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isMouseInside else { return }
                self.hoverBar.isHidden = true
            }
        })
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var mouseDownCanMoveWindow: Bool {
        !isAnnotating && !liveTextInteractive && !NSEvent.modifierFlags.contains(.command)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if !hoverBar.isHidden, hoverBar.frame.contains(local) {
            if let hit = hoverBar.hitTest(local), hit is NSControl {
                return hit
            }
        }
        if let overlay = annotationOverlay {
            return overlay.hitTest(local) ?? overlay
        }
        if NSEvent.modifierFlags.contains(.command) || !liveTextInteractive || liveTextOverlay.isHidden {
            return self
        }
        return super.hitTest(point)
    }

    @objc private func handleToggleAnnotate() {
        if isAnnotating {
            endAnnotation(commitImage: nil)
        } else {
            beginAnnotation()
        }
    }

    func beginAnnotation() {
        guard !isAnnotating, let hostWindow = window else { return }
        if liveTextInteractive {
            liveTextInteractive = false
            liveTextOverlay.isHidden = true
            liveTextButton?.persistentBackgroundColor = NSColor.clear.cgColor
            liveTextButton?.contentTintColor = CaptureHUDStyle.primaryInk
        }

        let overlay = CapturePinAnnotationOverlay(frame: bounds, baseImage: cgImage, scaleFactor: scaleFactor)
        overlay.autoresizingMask = [.width, .height]
        overlay.onCommitAndCopy = { [weak self] composited in
            guard let self else { return }
            self.endAnnotation(commitImage: composited)
            self.onRequestCopy?(composited)
        }
        overlay.onCommitAndSave = { [weak self] composited in
            guard let self else { return }
            self.endAnnotation(commitImage: composited)
            self.onRequestSave?(composited)
        }
        overlay.onCommitOnly = { [weak self] composited in
            self?.endAnnotation(commitImage: composited)
        }
        overlay.onRequestOCR = { [weak self] composited in
            self?.onRequestOCR?(composited)
        }
        overlay.onRequestTranslate = { [weak self] composited in
            self?.onRequestTranslate?(composited)
        }
        overlay.onCancel = { [weak self] in
            self?.endAnnotation(commitImage: nil)
        }

        addSubview(overlay, positioned: .below, relativeTo: hoverBar)
        annotationOverlay = overlay
        annotateButton?.persistentBackgroundColor = CaptureHUDStyle.activeFill.cgColor
        annotateButton?.contentTintColor = CaptureHUDStyle.activeInk
        overlay.presentToolbar(attachedTo: hostWindow)
    }

    func endAnnotation(commitImage: CGImage?) {
        annotationOverlay?.teardown()
        annotationOverlay?.removeFromSuperview()
        annotationOverlay = nil
        annotateButton?.persistentBackgroundColor = NSColor.clear.cgColor
        annotateButton?.contentTintColor = CaptureHUDStyle.primaryInk

        if let updated = commitImage {
            self.cgImage = updated
            self.nsImage = NSImage(
                cgImage: updated,
                size: NSSize(
                    width: CGFloat(updated.width) / self.scaleFactor,
                    height: CGFloat(updated.height) / self.scaleFactor
                )
            )
            self.imageView.image = self.nsImage
            self.hasAnalyzedLiveText = false
        }
    }

    @objc private func handleToggleLiveText() {
        guard ImageAnalyzer.isSupported else { return }
        liveTextInteractive.toggle()
        liveTextOverlay.isHidden = !liveTextInteractive
        liveTextButton?.persistentBackgroundColor = liveTextInteractive
            ? CaptureHUDStyle.activeFill.cgColor
            : NSColor.clear.cgColor
        liveTextButton?.contentTintColor = liveTextInteractive
            ? CaptureHUDStyle.activeInk
            : CaptureHUDStyle.primaryInk
        if liveTextInteractive && !hasAnalyzedLiveText {
            startLiveTextAnalysis()
        }
    }

    private func startLiveTextAnalysis() {
        hasAnalyzedLiveText = true
        analysisTask?.cancel()
        let img = nsImage
        analysisTask = Task { @MainActor [weak self] in
            let config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
            if let analysis = try? await Self.sharedAnalyzer.analyze(img, orientation: .up, configuration: config),
               !Task.isCancelled {
                self?.liveTextOverlay.analysis = analysis
            }
        }
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onRequestClose?()
            return
        }
        if event.modifierFlags.contains(.command) {
            dragStartEvent = event
            return
        }
        window?.performDrag(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartEvent else { return }
        let p0 = convert(start.locationInWindow, from: nil)
        let p1 = convert(event.locationInWindow, from: nil)
        guard hypot(p1.x - p0.x, p1.y - p0.y) >= 3.0 else { return }
        dragStartEvent = nil

        guard let fileURL = stageTemporaryPNG() else { return }
        lastStagedDragURL = fileURL
        let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        let thumbSize = NSSize(width: min(140, bounds.width), height: min(100, bounds.height))
        item.setDraggingFrame(
            NSRect(x: p1.x - thumbSize.width * 0.5, y: p1.y - thumbSize.height * 0.5, width: thumbSize.width, height: thumbSize.height),
            contents: imageView.image
        )
        beginDraggingSession(with: [item], event: start, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartEvent = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let url = lastStagedDragURL {
            lastStagedDragURL = nil
            // Keep the dropped PNG alive for 60s so Finder/Slack/Chrome can finish reading/uploading it.
            CaptureTempVault.shared.registerTransientFile(url, retainFor: 60)
        }
    }

    private func stageTemporaryPNG() -> URL? {
        guard let data = TerminalImagePasteboard.encodePNG(cgImage: cgImage, scaleFactor: scaleFactor) else {
            return nil
        }
        let url = CaptureTempVault.shared.makeFileURL(bucket: .pindrag, prefix: "Bench-Pin", ext: "png")
        try? data.write(to: url, options: .atomic)
        return url
    }

    @objc private func handleCopy() { onRequestCopy?(cgImage) }
    @objc private func handleOCR() { onRequestOCR?(cgImage) }
    @objc private func handleSave() { onRequestSave?(cgImage) }
    @objc private func handleClickThrough() { onToggleClickThrough?() }
    @objc private func handleResetScale() { onResetScale?() }
    @objc private func handleClose() {
        endAnnotation(commitImage: nil)
        onRequestClose?()
    }
}

// MARK: - Pin panel

@MainActor
final class CapturePinWindow: NSPanel {
    let pinID = UUID()
    let baseLogicalSize: NSSize
    private var currentScale: CGFloat = 1.0
    private(set) var isClickThrough = false

    var onClosed: ((UUID) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        initialFrame: NSRect,
        onCopy: @escaping (CGImage, CGFloat) -> Void,
        onOCR: @escaping (CGImage, NSRect) -> Void,
        onTranslate: @escaping (CGImage, CGFloat) -> Void,
        onSave: @escaping (CGImage, CGFloat) -> Void
    ) {
        let normScale = max(1.0, scaleFactor)
        let rawW = max(1, CGFloat(cgImage.width) / normScale)
        let rawH = max(1, CGFloat(cgImage.height) / normScale)
        // Preserve aspect ratio if image is very tiny.
        let minEdge = min(rawW, rawH)
        let boost = minEdge < 48 ? (48 / minEdge) : 1.0
        self.baseLogicalSize = NSSize(width: round(rawW * boost), height: round(rawH * boost))

        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isFloatingPanel = true
        isMovable = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = CapturePinContentView(
            frame: NSRect(origin: .zero, size: initialFrame.size),
            cgImage: cgImage,
            scaleFactor: normScale
        )
        view.onRequestCopy = { img in onCopy(img, normScale) }
        view.onRequestOCR = { [weak self] img in
            onOCR(img, self?.frame ?? initialFrame)
        }
        view.onRequestTranslate = { img in onTranslate(img, normScale) }
        view.onRequestSave = { img in onSave(img, normScale) }
        view.onToggleClickThrough = { [weak self] in self?.toggleClickThrough() }
        view.onResetScale = { [weak self] in self?.setZoomScale(1.0) }
        view.onRequestClose = { [weak self] in self?.closePin() }
        contentView = view
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.01 else { return }
        if event.modifierFlags.contains(.option) {
            let delta = dy * (event.hasPreciseScrollingDeltas ? 0.006 : 0.04)
            alphaValue = min(1.0, max(0.2, alphaValue + delta))
            return
        }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.06
        let factor = exp(dy * sensitivity)
        setZoomScale(currentScale * factor)
    }

    override func keyDown(with event: NSEvent) {
        if let pinView = contentView as? CapturePinContentView, pinView.isAnnotating {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 { // Esc
            closePin()
            return
        }
        if event.charactersIgnoringModifiers?.lowercased() == "p" {
            toggleClickThrough()
            return
        }
        // Arrow-key pixel nudge (1pt, or 10pt with Shift)
        if [123, 124, 125, 126].contains(Int(event.keyCode)) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var origin = frame.origin
            switch event.keyCode {
            case 123: origin.x -= step
            case 124: origin.x += step
            case 125: origin.y -= step
            case 126: origin.y += step
            default: break
            }
            setFrameOrigin(origin)
            return
        }
        super.keyDown(with: event)
    }

    func setZoomScale(_ scale: CGFloat) {
        let clamped = min(4.0, max(0.25, scale))
        currentScale = clamped
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let newSize = NSSize(
            width: round(baseLogicalSize.width * clamped),
            height: round(baseLogicalSize.height * clamped)
        )
        let newOrigin = NSPoint(
            x: round(center.x - newSize.width * 0.5),
            y: round(center.y - newSize.height * 0.5)
        )
        setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
    }

    func toggleClickThrough() {
        isClickThrough.toggle()
        ignoresMouseEvents = isClickThrough
        alphaValue = isClickThrough ? 0.72 : 1.0
        if isClickThrough {
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "贴图已开启鼠标穿透，可从菜单栏「解除全部贴图穿透」恢复",
                    icon: "hand.point.up.left",
                    tint: BenchTheme.capture
                )
            )
        }
    }

    func closePin() {
        (contentView as? CapturePinContentView)?.endAnnotation(commitImage: nil)
        orderOut(nil)
        contentView = nil
        onClosed?(pinID)
    }
}

// MARK: - Pin manager

@MainActor
final class CapturePinManager {
    private(set) var pins: [CapturePinWindow] = []

    var count: Int { pins.count }

    func pin(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        initialScreenFrame: NSRect?,
        onCopy: @escaping (CGImage, CGFloat) -> Void,
        onOCR: @escaping (CGImage, NSRect) -> Void,
        onTranslate: @escaping (CGImage, CGFloat) -> Void,
        onSave: @escaping (CGImage, CGFloat) -> Void
    ) {
        let normScale = max(1.0, scaleFactor)
        let rawW = max(1, CGFloat(cgImage.width) / normScale)
        let rawH = max(1, CGFloat(cgImage.height) / normScale)
        let minEdge = min(rawW, rawH)
        let boost = minEdge < 48 ? (48 / minEdge) : 1.0
        let logicalSize = NSSize(width: round(rawW * boost), height: round(rawH * boost))

        let frame: NSRect
        if let initialScreenFrame {
            frame = initialScreenFrame
        } else {
            let screen = ScreenCaptureService.activeScreen()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            frame = NSRect(
                x: round(screen.midX - logicalSize.width * 0.5),
                y: round(screen.midY - logicalSize.height * 0.5),
                width: logicalSize.width,
                height: logicalSize.height
            )
        }

        let window = CapturePinWindow(
            cgImage: cgImage,
            scaleFactor: normScale,
            initialFrame: frame,
            onCopy: onCopy,
            onOCR: onOCR,
            onTranslate: onTranslate,
            onSave: onSave
        )
        window.onClosed = { [weak self] id in
            self?.pins.removeAll { $0.pinID == id }
        }
        pins.append(window)
        window.orderFrontRegardless()
    }

    func disableAllClickThrough() {
        for pin in pins where pin.isClickThrough {
            pin.toggleClickThrough()
        }
    }

    func closeAll() {
        let current = pins
        pins.removeAll()
        for pin in current {
            pin.onClosed = nil
            pin.closePin()
        }
    }
}
