import AppKit
import CoreGraphics
import CoreMedia
import Foundation

// MARK: - Hollow click-through recording border

private final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: inset, xRadius: 4, yRadius: 4)
        NSColor.systemRed.withAlphaComponent(0.92).setStroke()
        path.lineWidth = 2.5
        path.setLineDash([7, 4], count: 2, phase: 0)
        path.stroke()
    }
}

// MARK: - Click ripple visual overlay

private final class RecordingClickRippleView: NSView {
    func pulse(at point: NSPoint) {
        let layer = CAShapeLayer()
        let startSize: CGFloat = 12
        let endSize: CGFloat = 46
        layer.frame = CGRect(x: point.x - endSize * 0.5, y: point.y - endSize * 0.5, width: endSize, height: endSize)
        layer.path = CGPath(ellipseIn: CGRect(origin: .zero, size: CGSize(width: endSize, height: endSize)), transform: nil)
        layer.fillColor = NSColor.systemRed.withAlphaComponent(0.24).cgColor
        layer.strokeColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        layer.lineWidth = 2.0
        self.layer?.addSublayer(layer)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = startSize / endSize
        scale.toValue = 1.0
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.95
        opacity.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 0.36
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        layer.add(group, forKey: "ripple")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            layer.removeFromSuperlayer()
        }
    }
}

// MARK: - Floating recording HUD bar

@MainActor
private final class RecordingControlBarView: NSView {
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let dot = NSView()
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let formatLabel = NSTextField(labelWithString: "MP4")

    init(frame frameRect: NSRect, format: CaptureRecordingFormat) {
        super.init(frame: frameRect)
        wantsLayer = true

        let bg = CaptureHUDStyle.makeGlassBackground(frame: bounds, cornerRadius: 12)
        addSubview(bg)

        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor(hex: 0xEF4444).cgColor
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.3
        pulse.duration = 0.75
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        dot.layer?.add(pulse, forKey: "recPulse")

        timerLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        timerLabel.textColor = CaptureHUDStyle.primaryInk
        timerLabel.translatesAutoresizingMaskIntoConstraints = false

        formatLabel.stringValue = format.title
        formatLabel.font = .systemFont(ofSize: 10, weight: .bold)
        formatLabel.textColor = CaptureHUDStyle.secondaryInk
        formatLabel.wantsLayer = true
        formatLabel.layer?.backgroundColor = CaptureHUDStyle.secondaryPillFill.cgColor
        formatLabel.layer?.cornerRadius = 4
        formatLabel.alignment = .center
        formatLabel.translatesAutoresizingMaskIntoConstraints = false

        let stopBtn = CaptureHoverButton(title: "完成") { [weak self] in self?.stopClicked() }
        stopBtn.font = .systemFont(ofSize: 11.5, weight: .semibold)
        stopBtn.contentTintColor = CaptureHUDStyle.primaryButtonInk
        stopBtn.persistentBackgroundColor = CaptureHUDStyle.primaryButtonFill.cgColor
        stopBtn.layer?.cornerRadius = 7.5
        stopBtn.layer?.cornerCurve = .continuous
        stopBtn.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = CaptureHoverButton { [weak self] in self?.cancelClicked() }
        cancelBtn.title = ""
        cancelBtn.toolTip = "取消录屏"
        cancelBtn.image = CaptureIconFactory.image(.cancel, pointSize: 15, tint: CaptureHUDStyle.dangerInk)
        cancelBtn.hoverFillColor = CaptureHUDStyle.dangerHoverFill
        cancelBtn.layer?.cornerRadius = 7
        cancelBtn.layer?.cornerCurve = .continuous
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        bg.addSubview(dot)
        bg.addSubview(timerLabel)
        bg.addSubview(formatLabel)
        bg.addSubview(stopBtn)
        bg.addSubview(cancelBtn)

        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            dot.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9),

            timerLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            timerLabel.centerYAnchor.constraint(equalTo: bg.centerYAnchor),

            formatLabel.leadingAnchor.constraint(equalTo: timerLabel.trailingAnchor, constant: 8),
            formatLabel.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            formatLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),

            cancelBtn.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -8),
            cancelBtn.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            cancelBtn.widthAnchor.constraint(equalToConstant: 26),
            cancelBtn.heightAnchor.constraint(equalToConstant: 26),

            stopBtn.trailingAnchor.constraint(equalTo: cancelBtn.leadingAnchor, constant: -6),
            stopBtn.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            stopBtn.widthAnchor.constraint(equalToConstant: 52),
            stopBtn.heightAnchor.constraint(equalToConstant: 25)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func updateElapsed(_ seconds: Int) {
        timerLabel.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    @objc private func stopClicked() { onStop?() }
    @objc private func cancelClicked() { onCancel?() }
}

private final class RecordingEncoderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _encoder: CaptureMediaEncoder?

    var encoder: CaptureMediaEncoder? {
        get { lock.withLock { _encoder } }
        set { lock.withLock { _encoder = newValue } }
    }
}

// MARK: - Screen recording session

@MainActor
final class CaptureRecordingSession {
    private let screen: NSScreen
    private let regionInScreenAppKit: NSRect
    private let options: CaptureRecordingOptions
    private let outputURL: URL
    private let onFinished: (URL?, String?) -> Void

    private var regionStream: CaptureRegionStream?
    private let encoderBox = RecordingEncoderBox()
    private var borderPanel: NSPanel?
    private var ripplePanel: NSPanel?
    private var controlPanel: NSPanel?
    private var controlBar: RecordingControlBarView?
    private var rippleView: RecordingClickRippleView?
    private var elapsedTimer: Timer?
    private var clickMonitor: Any?
    private var startedAt = Date()
    private var isStopping = false

    init(
        screen: NSScreen,
        regionInScreenAppKit: NSRect,
        options: CaptureRecordingOptions,
        outputURL: URL,
        onFinished: @escaping (URL?, String?) -> Void
    ) {
        self.screen = screen
        self.regionInScreenAppKit = regionInScreenAppKit
        self.options = options
        self.outputURL = outputURL
        self.onFinished = onFinished
    }

    func start() async -> Bool {
        let geometry = CaptureRegionStream.computeGeometry(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit,
            requireEvenDimensions: true
        )

        guard let encoder = CaptureMediaEncoder(
            outputURL: outputURL,
            width: geometry.pixelWidth,
            height: geometry.pixelHeight,
            options: options
        ) else { return false }
        encoderBox.encoder = encoder

        showOverlays()

        let box = encoderBox
        let stream = CaptureRegionStream(
            label: "recording",
            onVideoFrame: { sampleBuffer in
                box.encoder?.appendVideo(sampleBuffer: sampleBuffer)
            },
            onAudioSample: { sampleBuffer in
                box.encoder?.appendAudio(sampleBuffer: sampleBuffer)
            },
            onStreamError: { [weak self] error in
                self?.abortWithError("录屏中断：\(error.localizedDescription)")
            }
        )
        self.regionStream = stream

        var included: Set<Int> = []
        if let rippleNumber = ripplePanel?.windowNumber {
            included.insert(rippleNumber)
        }

        let cfg = CaptureRegionStream.Configuration(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit,
            fps: max(10, options.fps),
            showsCursor: true,
            capturesAudio: (options.format == .mp4 && options.captureSystemAudio),
            includedOwnWindowNumbers: included
        )

        do {
            try await stream.start(config: cfg, geometry: geometry)
            guard !isStopping else {
                await stream.stop()
                return false
            }
            startTimerAndClickRipple()
            return true
        } catch {
            isStopping = true
            teardownUIAndMonitors()
            let activeStream = regionStream
            let activeEncoder = encoderBox.encoder
            regionStream = nil
            encoderBox.encoder = nil
            await activeStream?.stop()
            activeEncoder?.cancel()
            return false
        }
    }

    func finish() {
        guard !isStopping else { return }
        isStopping = true
        teardownUIAndMonitors()
        let activeStream = regionStream
        let activeEncoder = encoderBox.encoder
        regionStream = nil
        encoderBox.encoder = nil

        Task { @MainActor in
            await activeStream?.stop()
            let result = await activeEncoder?.finish() ?? (url: nil, error: nil)
            self.onFinished(result.url, result.error)
        }
    }

    func cancel() {
        abortWithError(nil)
    }

    private func abortWithError(_ errorMessage: String?) {
        guard !isStopping else { return }
        isStopping = true
        teardownUIAndMonitors()
        let activeStream = regionStream
        let activeEncoder = encoderBox.encoder
        regionStream = nil
        encoderBox.encoder = nil

        Task { @MainActor in
            await activeStream?.stop()
            activeEncoder?.cancel()
            self.onFinished(nil, errorMessage)
        }
    }

    private func showOverlays() {
        let borderFrame = regionInScreenAppKit.insetBy(dx: -3, dy: -3)
        let bp = NSPanel(
            contentRect: borderFrame,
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
        bp.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: borderFrame.size))
        bp.orderFrontRegardless()
        self.borderPanel = bp

        if options.showClickRipple {
            let rp = NSPanel(
                contentRect: regionInScreenAppKit,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            rp.level = .floating
            rp.isOpaque = false
            rp.backgroundColor = .clear
            rp.hasShadow = false
            rp.ignoresMouseEvents = true
            rp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let rv = RecordingClickRippleView(frame: NSRect(origin: .zero, size: regionInScreenAppKit.size))
            rv.wantsLayer = true
            rp.contentView = rv
            rp.orderFrontRegardless()
            self.ripplePanel = rp
            self.rippleView = rv
        }

        let barSize = NSSize(width: 248, height: 38)
        let visible = screen.visibleFrame
        var bx = regionInScreenAppKit.midX - barSize.width * 0.5
        bx = min(max(visible.minX + 8, bx), visible.maxX - barSize.width - 8)
        var by = regionInScreenAppKit.minY - barSize.height - 10
        if by < visible.minY + 8 {
            by = min(visible.maxY - barSize.height - 8, regionInScreenAppKit.maxY + 10)
        }

        let cp = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: round(bx), y: round(by)), size: barSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cp.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        cp.isOpaque = false
        cp.backgroundColor = .clear
        cp.hasShadow = true
        cp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bar = RecordingControlBarView(frame: NSRect(origin: .zero, size: barSize), format: options.format)
        bar.onStop = { [weak self] in self?.finish() }
        bar.onCancel = { [weak self] in self?.cancel() }
        cp.contentView = bar
        cp.orderFrontRegardless()
        self.controlPanel = cp
        self.controlBar = bar
    }

    private func startTimerAndClickRipple() {
        startedAt = Date()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let elapsed = Int(Date().timeIntervalSince(self.startedAt))
                self.controlBar?.updateElapsed(elapsed)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer

        if options.showClickRipple {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                let loc = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    guard let self, let rp = self.ripplePanel, rp.frame.contains(loc) else { return }
                    let local = NSPoint(x: loc.x - rp.frame.minX, y: loc.y - rp.frame.minY)
                    self.rippleView?.pulse(at: local)
                }
            }
        }
    }

    private func teardownUIAndMonitors() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        borderPanel?.orderOut(nil)
        borderPanel?.contentView = nil
        borderPanel = nil
        ripplePanel?.orderOut(nil)
        ripplePanel?.contentView = nil
        ripplePanel = nil
        controlPanel?.orderOut(nil)
        controlPanel?.contentView = nil
        controlPanel = nil
        controlBar = nil
        rippleView = nil
    }
}
