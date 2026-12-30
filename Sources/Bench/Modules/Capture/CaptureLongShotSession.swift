import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

private final class LongShotFrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private let stitcher: CaptureScrollStitcher
    private var lastSampleTime: CFTimeInterval = 0

    init(scaleFactor: CGFloat) {
        self.stitcher = CaptureScrollStitcher(scaleFactor: scaleFactor)
    }

    func process(pixelBuffer: CVPixelBuffer) -> (result: CaptureScrollFeedResult, totalHeight: Int, preview: CGImage?)? {
        let now = CACurrentMediaTime()
        return lock.withLock {
            if now - lastSampleTime < 0.12 { return nil }
            lastSampleTime = now
            guard let cgImage = Self.makeCGImage(from: pixelBuffer) else { return nil }
            let res = stitcher.feed(cgImage)
            switch res {
            case .initialized, .appendedDown, .prependedUp:
                return (res, stitcher.totalPixelHeight, stitcher.renderPreviewImage())
            case .unchanged, .noOverlap:
                return nil
            }
        }
    }

    func undo() -> (Int, CGImage?) {
        lock.withLock {
            _ = stitcher.undoLastSegment()
            return (stitcher.totalPixelHeight, stitcher.renderPreviewImage())
        }
    }

    func finalImage() -> CGImage? {
        lock.withLock { stitcher.renderStitchedImage() }
    }

    private static func makeCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return nil }
        return ctx.makeImage()
    }
}

// MARK: - Full-screen dimmed backdrop with crisp selection cutout

private final class LongShotBackdropView: NSView {
    private let cutoutRect: NSRect

    init(frame frameRect: NSRect, cutoutRect: NSRect) {
        self.cutoutRect = cutoutRect
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // Dim everything outside the active capture region (even-odd cutout)
        let maskPath = NSBezierPath(rect: bounds)
        maskPath.append(NSBezierPath(rect: cutoutRect))
        maskPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.32).setFill()
        maskPath.fill()

        // Crisp 2pt solid accent border hugging the outer edge of the capture region
        let borderRect = cutoutRect.insetBy(dx: -1.0, dy: -1.0)
        let borderPath = NSBezierPath(rect: borderRect)
        CaptureHUDStyle.accentColor.withAlphaComponent(0.95).setStroke()
        borderPath.lineWidth = 2.0
        borderPath.stroke()
    }
}

private final class FlippedPreviewImageView: NSImageView {
    override var isFlipped: Bool { true }
}

// MARK: - Pure preview-only card (no buttons, no clutter)

@MainActor
private final class LongShotPreviewView: NSView {
    private let scrollView = NSScrollView()
    private let imageView = FlippedPreviewImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.8
        layer?.borderColor = NSColor.black.withAlphaComponent(0.14).cgColor

        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignTop
        imageView.wantsLayer = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = imageView

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func update(preview: CGImage?, scrollToTop: Bool = false) {
        guard let preview, preview.width > 0, preview.height > 0 else { return }
        let contentW = max(120, scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        let scaledH = max(1, round(contentW * CGFloat(preview.height) / CGFloat(preview.width)))
        let displaySize = NSSize(width: contentW, height: scaledH)
        imageView.frame = NSRect(origin: .zero, size: displaySize)
        imageView.image = NSImage(cgImage: preview, size: displaySize)
        let clipHeight = scrollView.contentView.bounds.height
        if scrollToTop {
            scrollView.contentView.scroll(to: .zero)
        } else if scaledH > clipHeight {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: scaledH - clipHeight))
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

// MARK: - Independent floating action toolbar (anchored below selection bottom-right)

@MainActor
private final class LongShotIconButton: NSButton {
    private var tracking: NSTrackingArea?
    private let hoverFill: NSColor

    init(symbol: String, tint: NSColor, tooltip: String, hoverFill: NSColor = NSColor.black.withAlphaComponent(0.07), target: AnyObject?, action: Selector?) {
        self.hoverFill = hoverFill
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 28))
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        self.target = target
        self.action = action
        self.toolTip = tooltip
        self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold))
        self.contentTintColor = tint
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = hoverFill.cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

@MainActor
private final class LongShotToolbarView: NSView {
    var onToggleAutoScroll: (() -> Void)?
    var onUndo: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private let heightLabel = NSTextField(labelWithString: "滚动拼接中…")
    private let autoScrollBtn = CaptureHoverButton(title: "自动滚动")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let bg = CaptureHUDStyle.makeGlassBackground(frame: bounds, cornerRadius: 12)
        addSubview(bg)

        heightLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        heightLabel.textColor = CaptureHUDStyle.secondaryInk
        heightLabel.translatesAutoresizingMaskIntoConstraints = false

        autoScrollBtn.onAction = { [weak self] in self?.onToggleAutoScroll?() }
        autoScrollBtn.imagePosition = .imageLeading
        autoScrollBtn.imageHugsTitle = true
        autoScrollBtn.font = .systemFont(ofSize: 11, weight: .semibold)
        autoScrollBtn.layer?.cornerRadius = 7
        autoScrollBtn.layer?.cornerCurve = .continuous
        autoScrollBtn.toolTip = "自动向下滚动拼接（移开鼠标或触底自动停止）"
        autoScrollBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            autoScrollBtn.widthAnchor.constraint(equalToConstant: 78),
            autoScrollBtn.heightAnchor.constraint(equalToConstant: 26)
        ])
        setAutoScrolling(false)

        let sep = CaptureHUDStyle.makeSeparator(height: 16)

        let undoBtn = LongShotIconButton(
            symbol: "arrow.uturn.backward",
            tint: CaptureHUDStyle.primaryInk,
            tooltip: "撤回上一段",
            hoverFill: CaptureHUDStyle.hoverFill,
            target: self,
            action: #selector(undoTapped)
        )
        let cancelBtn = LongShotIconButton(
            symbol: "xmark",
            tint: CaptureHUDStyle.dangerInk,
            tooltip: "取消长截图",
            hoverFill: CaptureHUDStyle.dangerHoverFill,
            target: self,
            action: #selector(cancelTapped)
        )
        let finishBtn = LongShotIconButton(
            symbol: "checkmark",
            tint: CaptureHUDStyle.successInk,
            tooltip: "完成并保存长截图",
            hoverFill: CaptureHUDStyle.successHoverFill,
            target: self,
            action: #selector(finishTapped)
        )

        let stack = NSStackView(views: [heightLabel, autoScrollBtn, sep, undoBtn, cancelBtn, finishBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: bg.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func update(totalHeight: Int) {
        heightLabel.stringValue = "\(totalHeight) px"
    }

    func setAutoScrolling(_ active: Bool) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let symbol = active ? "stop.circle.fill" : "arrow.down.circle"
        let ink = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.primaryInk
        autoScrollBtn.title = active ? "停止" : "自动滚动"
        autoScrollBtn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        autoScrollBtn.contentTintColor = ink
        autoScrollBtn.persistentBackgroundColor = active
            ? CaptureHUDStyle.activeFill.cgColor
            : CaptureHUDStyle.secondaryPillFill.cgColor
    }

    @objc private func undoTapped() { onUndo?() }
    @objc private func finishTapped() { onFinish?() }
    @objc private func cancelTapped() { onCancel?() }
}

// MARK: - Live long-shot session

@MainActor
final class CaptureLongShotSession {
    private let screen: NSScreen
    private let regionInScreenAppKit: NSRect
    private let onFinished: (CGImage?, CGFloat, String?) -> Void

    private var regionStream: CaptureRegionStream?
    private let frameBox: LongShotFrameBox
    private var backdropPanel: NSPanel?
    private var previewPanel: NSPanel?
    private var previewView: LongShotPreviewView?
    private var toolbarPanel: NSPanel?
    private var toolbarView: LongShotToolbarView?
    private var isStopping = false
    private var isAutoScrolling = false
    private var autoScrollTimer: Timer?
    private var autoScrollClickMonitor: Any?
    private var autoScrollStartedAt: Date = .distantPast
    private var autoScrollAnchorMouse: NSPoint = .zero
    private var lastObservedHeight: Int = 0
    private var stalledAutoScrollTicks: Int = 0

    init(
        screen: NSScreen,
        regionInScreenAppKit: NSRect,
        onFinished: @escaping (CGImage?, CGFloat, String?) -> Void
    ) {
        self.screen = screen
        self.regionInScreenAppKit = regionInScreenAppKit
        self.onFinished = onFinished
        self.frameBox = LongShotFrameBox(scaleFactor: max(1.0, screen.backingScaleFactor))
    }

    func start() async -> Bool {
        let geometry = CaptureRegionStream.computeGeometry(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit,
            requireEvenDimensions: false
        )

        showOverlays()

        let box = frameBox
        let stream = CaptureRegionStream(
            label: "longshot",
            onVideoFrame: { [weak self] sampleBuffer in
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                      let update = box.process(pixelBuffer: pixelBuffer) else { return }
                Task { @MainActor [weak self] in
                    let scrollToTop: Bool
                    if case .prependedUp = update.result { scrollToTop = true } else { scrollToTop = false }
                    self?.lastObservedHeight = update.totalHeight
                    self?.stalledAutoScrollTicks = 0
                    self?.previewView?.update(preview: update.preview, scrollToTop: scrollToTop)
                    self?.toolbarView?.update(totalHeight: update.totalHeight)
                }
            },
            onAudioSample: nil,
            onStreamError: { [weak self] error in
                self?.abortWithError("长截图中断：\(error.localizedDescription)")
            }
        )
        self.regionStream = stream

        let cfg = CaptureRegionStream.Configuration(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit,
            fps: 10,
            showsCursor: false,
            capturesAudio: false,
            includedOwnWindowNumbers: []
        )

        do {
            try await stream.start(config: cfg, geometry: geometry)
            guard !isStopping else {
                await stream.stop()
                return false
            }
            return true
        } catch {
            isStopping = true
            teardownOverlays()
            let activeStream = regionStream
            regionStream = nil
            await activeStream?.stop()
            return false
        }
    }

    func finish() {
        guard !isStopping else { return }
        isStopping = true
        teardownOverlays()
        let activeStream = regionStream
        regionStream = nil
        let scale = max(1.0, screen.backingScaleFactor)

        Task { @MainActor in
            await activeStream?.stop()
            let final = self.frameBox.finalImage()
            self.onFinished(final, scale, nil)
        }
    }

    func cancel() {
        abortWithError(nil)
    }

    private func abortWithError(_ errorMessage: String?) {
        guard !isStopping else { return }
        isStopping = true
        teardownOverlays()
        let activeStream = regionStream
        regionStream = nil

        Task { @MainActor in
            await activeStream?.stop()
            self.onFinished(nil, 1.0, errorMessage)
        }
    }

    private func showOverlays() {
        let screenFrame = screen.frame
        let cutoutInBackdrop = NSRect(
            x: regionInScreenAppKit.origin.x - screenFrame.origin.x,
            y: regionInScreenAppKit.origin.y - screenFrame.origin.y,
            width: regionInScreenAppKit.width,
            height: regionInScreenAppKit.height
        )

        // 1. Full-screen dimmed backdrop with transparent cutout + solid accent border
        let bp = NSPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bp.level = .floating
        bp.isOpaque = false
        bp.backgroundColor = .clear
        bp.hasShadow = false
        bp.ignoresMouseEvents = true
        bp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bp.contentView = LongShotBackdropView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            cutoutRect: cutoutInBackdrop
        )
        bp.orderFrontRegardless()
        self.backdropPanel = bp

        // 2. Pure preview card placed cleanly beside the selection (left preferred if right lacks space)
        let visible = screen.visibleFrame
        let previewWidth: CGFloat = 248
        let previewHeight = min(460, max(240, regionInScreenAppKit.height * 0.72))
        let previewSize = NSSize(width: previewWidth, height: round(previewHeight))

        var px = regionInScreenAppKit.minX - previewSize.width - 14
        if px < visible.minX + 8 {
            px = min(visible.maxX - previewSize.width - 8, regionInScreenAppKit.maxX + 14)
        }
        let py = min(
            max(visible.minY + 12, regionInScreenAppKit.minY),
            visible.maxY - previewSize.height - 12
        )

        let pp = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: round(px), y: round(py)), size: previewSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pp.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        pp.isOpaque = false
        pp.backgroundColor = .clear
        pp.hasShadow = true
        pp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let pv = LongShotPreviewView(frame: NSRect(origin: .zero, size: previewSize))
        pp.contentView = pv
        pp.orderFrontRegardless()
        self.previewPanel = pp
        self.previewView = pv

        // 3. Independent floating action toolbar anchored at selection bottom-right
        let toolbarSize = NSSize(width: 288, height: 38)
        let tx = min(
            max(visible.minX + 8, regionInScreenAppKit.maxX - toolbarSize.width),
            visible.maxX - toolbarSize.width - 8
        )
        var ty = regionInScreenAppKit.minY - toolbarSize.height - 10
        if ty < visible.minY + 8 {
            // If selection reaches screen bottom, anchor neatly above selection top-right or inside bottom-right
            let aboveTop = regionInScreenAppKit.maxY + 10
            if aboveTop + toolbarSize.height <= visible.maxY - 8 {
                ty = aboveTop
            } else {
                ty = visible.minY + 12
            }
        }

        let tp = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: round(tx), y: round(ty)), size: toolbarSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        tp.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        tp.isOpaque = false
        tp.backgroundColor = .clear
        tp.hasShadow = true
        tp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let tv = LongShotToolbarView(frame: NSRect(origin: .zero, size: toolbarSize))
        tv.onToggleAutoScroll = { [weak self] in self?.toggleAutoScroll() }
        tv.onUndo = { [weak self] in
            guard let self else { return }
            self.stopAutoScroll()
            let (h, img) = self.frameBox.undo()
            self.lastObservedHeight = h
            self.previewView?.update(preview: img)
            self.toolbarView?.update(totalHeight: h)
        }
        tv.onFinish = { [weak self] in self?.finish() }
        tv.onCancel = { [weak self] in self?.cancel() }
        tp.contentView = tv
        tp.orderFrontRegardless()
        self.toolbarPanel = tp
        self.toolbarView = tv
    }

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
        } else {
            startAutoScroll()
        }
    }

    private func startAutoScroll() {
        guard !isStopping, !isAutoScrolling else { return }
        isAutoScrolling = true
        stalledAutoScrollTicks = 0
        autoScrollStartedAt = Date()
        toolbarView?.setAutoScrolling(true)

        // Move pointer cleanly to center of capture region so synthetic wheel events scroll the target view.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let centerAppKit = NSPoint(x: regionInScreenAppKit.midX, y: regionInScreenAppKit.midY)
        let centerQuartz = CGPoint(x: centerAppKit.x, y: primaryHeight - centerAppKit.y)
        CGWarpMouseCursorPosition(centerQuartz)
        autoScrollAnchorMouse = NSEvent.mouseLocation

        autoScrollClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAutoScrolling else { return }
                if Date().timeIntervalSince(self.autoScrollStartedAt) > 0.25 {
                    self.stopAutoScroll()
                }
            }
        }

        let timer = Timer(timeInterval: 0.14, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isAutoScrolling, !self.isStopping else { return }
                let nowMouse = NSEvent.mouseLocation
                if hypot(nowMouse.x - self.autoScrollAnchorMouse.x, nowMouse.y - self.autoScrollAnchorMouse.y) > 48 {
                    self.stopAutoScroll()
                    return
                }
                if let ev = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: -56,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    ev.post(tap: .cghidEventTap)
                }
                self.stalledAutoScrollTicks += 1
                if self.stalledAutoScrollTicks >= 9 {
                    self.stopAutoScroll()
                    NotificationCenter.default.post(
                        name: .benchToast,
                        object: ToastMessage(
                            text: "已滚到底部，自动滚动已停止",
                            icon: "arrow.down.to.line",
                            tint: BenchTheme.capture
                        )
                    )
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoScrollTimer = timer
    }

    private func stopAutoScroll() {
        isAutoScrolling = false
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        if let autoScrollClickMonitor {
            NSEvent.removeMonitor(autoScrollClickMonitor)
            self.autoScrollClickMonitor = nil
        }
        toolbarView?.setAutoScrolling(false)
    }

    private func teardownOverlays() {
        stopAutoScroll()
        backdropPanel?.orderOut(nil)
        backdropPanel?.contentView = nil
        backdropPanel = nil
        previewPanel?.orderOut(nil)
        previewPanel?.contentView = nil
        previewPanel = nil
        previewView = nil
        toolbarPanel?.orderOut(nil)
        toolbarPanel?.contentView = nil
        toolbarPanel = nil
        toolbarView = nil
    }
}
