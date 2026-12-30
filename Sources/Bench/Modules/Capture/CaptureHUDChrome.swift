import AppKit
import CoreGraphics
import Foundation

// MARK: - Shared HUD Styling & Core Types

enum CaptureHUDStyle {
    static let cobalt = NSColor(hex: 0x2F6698)
    static let accent = NSColor(hex: 0x64A5E0)

    @MainActor
    static var isDark: Bool {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    @MainActor
    static var accentColor: NSColor {
        isDark ? accent : cobalt
    }

    @MainActor
    static var surfaceColor: NSColor {
        isDark
            ? NSColor(hex: 0x1B222D, alpha: 0.94)
            : NSColor(hex: 0xFFFFFF, alpha: 0.96)
    }

    @MainActor
    static var elevatedSurfaceColor: NSColor {
        isDark
            ? NSColor(hex: 0x222B38, alpha: 0.96)
            : NSColor(hex: 0xFFFFFF, alpha: 0.98)
    }

    @MainActor
    static var borderColor: NSColor {
        isDark
            ? NSColor(hex: 0xD2E4F5, alpha: 0.14)
            : NSColor(hex: 0x172B40, alpha: 0.11)
    }

    @MainActor
    static var separatorColor: NSColor {
        isDark
            ? NSColor(hex: 0xD2E4F5, alpha: 0.14)
            : NSColor(hex: 0x172B40, alpha: 0.11)
    }

    @MainActor
    static var primaryInk: NSColor {
        isDark ? NSColor(hex: 0xEBF1F7) : NSColor(hex: 0x131E2A)
    }

    @MainActor
    static var secondaryInk: NSColor {
        isDark ? NSColor(hex: 0x95A8BC) : NSColor(hex: 0x4C6075)
    }

    @MainActor
    static var hoverFill: NSColor {
        isDark
            ? NSColor(hex: 0xE2EFFC, alpha: 0.10)
            : NSColor(hex: 0x172B40, alpha: 0.065)
    }

    @MainActor
    static var activeFill: NSColor {
        isDark
            ? NSColor(hex: 0x64A5E0, alpha: 0.22)
            : NSColor(hex: 0x2F6698, alpha: 0.13)
    }

    @MainActor
    static var activeInk: NSColor {
        isDark ? NSColor(hex: 0x7AB6EC) : cobalt
    }

    @MainActor
    static var primaryButtonFill: NSColor {
        isDark ? accent : cobalt
    }

    @MainActor
    static var primaryButtonInk: NSColor {
        isDark ? NSColor(hex: 0x0A1118) : .white
    }

    @MainActor
    static var secondaryPillFill: NSColor {
        isDark
            ? NSColor(hex: 0xE2EFFC, alpha: 0.11)
            : NSColor(hex: 0x172B40, alpha: 0.07)
    }

    @MainActor
    static var dangerInk: NSColor {
        isDark ? NSColor(hex: 0xEB7070) : NSColor(hex: 0xC64444)
    }

    @MainActor
    static var dangerHoverFill: NSColor {
        dangerInk.withAlphaComponent(isDark ? 0.18 : 0.11)
    }

    @MainActor
    static var successInk: NSColor {
        isDark ? NSColor(hex: 0x4BC5A2) : NSColor(hex: 0x1F8A6E)
    }

    @MainActor
    static var successHoverFill: NSColor {
        successInk.withAlphaComponent(isDark ? 0.18 : 0.12)
    }

    @MainActor
    static func applyShadow(to view: NSView) {
        view.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.16)
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowBlurRadius = isDark ? 16 : 14
        view.shadow = shadow
    }

    @MainActor
    static func apply(
        to panel: NSVisualEffectView,
        radius: CGFloat,
        borderColor customBorder: NSColor? = nil,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    ) {
        panel.material = .popover
        panel.blendingMode = blendingMode
        panel.state = .active
        panel.appearance = nil
        panel.wantsLayer = true
        panel.layer?.backgroundColor = surfaceColor.cgColor
        panel.layer?.cornerRadius = radius
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 0.8
        panel.layer?.borderColor = (customBorder ?? borderColor).cgColor
    }

    @MainActor
    static func makeGlassBackground(
        frame: NSRect,
        cornerRadius: CGFloat,
        borderColor customBorder: NSColor? = nil,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) -> NSVisualEffectView {
        let bg = NSVisualEffectView(frame: frame)
        bg.autoresizingMask = [.width, .height]
        apply(to: bg, radius: cornerRadius, borderColor: customBorder, blendingMode: blendingMode)
        return bg
    }

    @MainActor
    static func makeSeparator(height: CGFloat = 18) -> NSView {
        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = separatorColor.cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: height)
        ])
        return sep
    }
}

enum CaptureSelectionHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func center(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    var cursor: NSCursor {
        switch self {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .crosshair
        }
    }

    func resizedRect(from original: CGRect, to point: CGPoint, within bounds: CGRect) -> CGRect {
        var minX = original.minX
        var maxX = original.maxX
        var minY = original.minY
        var maxY = original.maxY

        let px = min(max(point.x, bounds.minX), bounds.maxX)
        let py = min(max(point.y, bounds.minY), bounds.maxY)

        switch self {
        case .topLeft:     minX = px; minY = py
        case .top:         minY = py
        case .topRight:    maxX = px; minY = py
        case .right:       maxX = px
        case .bottomRight: maxX = px; maxY = py
        case .bottom:      maxY = py
        case .bottomLeft:  minX = px; maxY = py
        case .left:        minX = px
        }

        let x0 = min(minX, maxX)
        let y0 = min(minY, maxY)
        let w = max(8, abs(maxX - minX))
        let h = max(8, abs(maxY - minY))
        return CGRect(x: x0, y: y0, width: w, height: h).intersection(bounds)
    }
}

enum CaptureSessionMode: Int, CaseIterable {
    case screenshot = 0
    case longShot
    case record

    var title: String {
        switch self {
        case .screenshot: return "截图"
        case .longShot: return "长截图"
        case .record: return "录屏"
        }
    }

    var shortcutKey: String {
        switch self {
        case .screenshot: return "S"
        case .longShot: return "L"
        case .record: return "V"
        }
    }

    var iconKind: CaptureIconKind {
        switch self {
        case .screenshot: return .modeCapture
        case .longShot: return .modeLongShot
        case .record: return .modeRecord
        }
    }

    var tooltip: CaptureTooltipInfo {
        switch self {
        case .screenshot:
            return CaptureTooltipInfo(title: "区域截图", shortcut: "S", detail: "冻结选区、标注、识字与贴图")
        case .longShot:
            return CaptureTooltipInfo(title: "滚动长截图", shortcut: "L", detail: "选区后上下双向滚动拼接长图")
        case .record:
            return CaptureTooltipInfo(title: "区域录屏", shortcut: "V", detail: "框选区域后可选择 MP4 / GIF 并开始录制")
        }
    }
}

struct CaptureTooltipInfo: Equatable {
    let title: String
    let shortcut: String
    let detail: String
}

// MARK: - Closure-backed Hover Button (zero NSButton.tag hacks)

@MainActor
final class CaptureHoverButton: NSButton {
    var hoverTooltip: CaptureTooltipInfo?
    var hoverFillColor: NSColor = CaptureHUDStyle.hoverFill
    var persistentBackgroundColor: CGColor = NSColor.clear.cgColor {
        didSet {
            if !isHovering {
                layer?.backgroundColor = persistentBackgroundColor
            }
        }
    }
    var onAction: (() -> Void)?
    var onHoverChanged: ((CaptureHoverButton, Bool) -> Void)?
    private var isHovering = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        target = self
        action = #selector(fireAction)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    convenience init(title: String = "", onAction: (() -> Void)? = nil) {
        self.init(frame: .zero)
        self.title = title
        self.onAction = onAction
    }

    @objc private func fireAction() {
        onAction?()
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
        isHovering = true
        if persistentBackgroundColor == NSColor.clear.cgColor {
            layer?.backgroundColor = hoverFillColor.cgColor
        }
        onHoverChanged?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        layer?.backgroundColor = persistentBackgroundColor
        onHoverChanged?(self, false)
    }
}

// MARK: - Instant Hover Tooltip Pill

@MainActor
final class CaptureHoverTooltipView: NSView {
    private let bg = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let keyLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        bg.wantsLayer = true
        bg.layer?.backgroundColor = CaptureHUDStyle.elevatedSurfaceColor.cgColor
        bg.layer?.cornerRadius = 8.5
        bg.layer?.cornerCurve = .continuous
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = CaptureHUDStyle.borderColor.cgColor
        bg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bg)
        CaptureHUDStyle.applyShadow(to: self)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = CaptureHUDStyle.primaryInk

        keyLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        keyLabel.textColor = CaptureHUDStyle.secondaryInk
        keyLabel.wantsLayer = true
        keyLabel.layer?.backgroundColor = CaptureHUDStyle.secondaryPillFill.cgColor
        keyLabel.layer?.cornerRadius = 4
        keyLabel.alignment = .center

        detailLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        detailLabel.textColor = CaptureHUDStyle.secondaryInk

        let topRow = NSStackView(views: [titleLabel, keyLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        let vStack = NSStackView(views: [topRow, detailLabel])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 2
        vStack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(vStack)

        NSLayoutConstraint.activate([
            bg.leadingAnchor.constraint(equalTo: leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: trailingAnchor),
            bg.topAnchor.constraint(equalTo: topAnchor),
            bg.bottomAnchor.constraint(equalTo: bottomAnchor),
            vStack.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 10),
            vStack.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -10),
            vStack.topAnchor.constraint(equalTo: bg.topAnchor, constant: 6),
            vStack.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func configure(_ info: CaptureTooltipInfo) -> NSSize {
        titleLabel.stringValue = info.title
        keyLabel.stringValue = " \(info.shortcut) "
        keyLabel.isHidden = info.shortcut.isEmpty
        detailLabel.stringValue = info.detail
        layoutSubtreeIfNeeded()
        let fit = fittingSize
        return NSSize(width: ceil(max(110, fit.width)), height: ceil(max(42, fit.height)))
    }
}

// MARK: - Lark-style Top Mode Switcher (截图 S | 长截图 L | 录屏 V)

@MainActor
final class CaptureTopModeBar: NSView {
    override var isFlipped: Bool { true }

    var selectedMode: CaptureSessionMode = .screenshot { didSet { refreshSelection() } }
    var onSelectMode: ((CaptureSessionMode) -> Void)?
    var onHoverTooltip: ((CaptureTooltipInfo?, NSView?) -> Void)?

    static let barSize = NSSize(width: 286, height: 34)

    private let effectView = NSVisualEffectView()
    private var modeButtons: [CaptureSessionMode: CaptureHoverButton] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        buildUI()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        CaptureHUDStyle.applyShadow(to: self)
        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        CaptureHUDStyle.apply(to: effectView, radius: 17)
        addSubview(effectView)

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        for mode in CaptureSessionMode.allCases {
            let btn = CaptureHoverButton { [weak self] in
                self?.selectedMode = mode
                self?.onSelectMode?(mode)
            }
            btn.hoverTooltip = mode.tooltip
            btn.onHoverChanged = { [weak self] sender, entered in
                self?.onHoverTooltip?(entered ? sender.hoverTooltip : nil, entered ? sender : nil)
            }
            btn.layer?.cornerRadius = 13
            btn.layer?.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.imagePosition = .imageLeading
            btn.imageHugsTitle = true

            let width: CGFloat = (mode == .longShot) ? 98 : 86
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: width),
                btn.heightAnchor.constraint(equalToConstant: 26)
            ])
            modeButtons[mode] = btn
            stack.addArrangedSubview(btn)
        }

        refreshSelection()
    }

    private func refreshSelection() {
        for (mode, btn) in modeButtons {
            let active = (mode == selectedMode)
            let ink = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.primaryInk
            let keyInk = active
                ? CaptureHUDStyle.activeInk.withAlphaComponent(0.75)
                : CaptureHUDStyle.secondaryInk.withAlphaComponent(0.72)
            let attr = NSMutableAttributedString(
                string: mode.title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: active ? .semibold : .medium),
                    .foregroundColor: ink
                ]
            )
            attr.append(NSAttributedString(
                string: " \(mode.shortcutKey)",
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: keyInk
                ]
            ))
            btn.attributedTitle = attr
            btn.image = CaptureIconFactory.image(mode.iconKind, pointSize: 14, tint: ink)
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
            btn.alphaValue = active ? 1.0 : 0.88
        }
    }
}

// MARK: - Dedicated Lark-style Recording Start Bar

@MainActor
final class CaptureRecordStartBar: NSView {
    var recordingFormat: CaptureRecordingFormat {
        didSet { refreshUI() }
    }
    var captureSystemAudio: Bool {
        didSet { refreshUI() }
    }

    var onFormatChanged: ((CaptureRecordingFormat) -> Void)?
    var onSystemAudioChanged: ((Bool) -> Void)?
    var onStartRecord: (() -> Void)?
    var onCancel: (() -> Void)?

    static let barSize = NSSize(width: 336, height: 40)

    private let effectView = NSVisualEffectView()
    private var mp4Btn: CaptureHoverButton!
    private var gifBtn: CaptureHoverButton!
    private var audioBtn: CaptureHoverButton!

    init(frame frameRect: NSRect, initialFormat: CaptureRecordingFormat, initialAudio: Bool) {
        self.recordingFormat = initialFormat
        self.captureSystemAudio = initialAudio
        super.init(frame: frameRect)
        wantsLayer = true
        buildUI()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        CaptureHUDStyle.applyShadow(to: self)
        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        CaptureHUDStyle.apply(to: effectView, radius: 12)
        addSubview(effectView)

        mp4Btn = makeOption("MP4", width: 44) { [weak self] in
            self?.recordingFormat = .mp4
            self?.onFormatChanged?(.mp4)
        }
        gifBtn = makeOption("GIF", width: 42) { [weak self] in
            self?.recordingFormat = .gif
            self?.onFormatChanged?(.gif)
        }
        audioBtn = makeOption("系统音频", width: 82) { [weak self] in
            guard let self else { return }
            self.captureSystemAudio.toggle()
            self.onSystemAudioChanged?(self.captureSystemAudio)
        }
        audioBtn.imagePosition = .imageLeading
        audioBtn.imageHugsTitle = true

        let cancelBtn = CaptureHoverButton { [weak self] in self?.onCancel?() }
        cancelBtn.image = CaptureIconFactory.image(.cancel, pointSize: 15, tint: CaptureHUDStyle.dangerInk)
        cancelBtn.hoverFillColor = CaptureHUDStyle.dangerHoverFill
        cancelBtn.layer?.cornerRadius = 7
        cancelBtn.layer?.cornerCurve = .continuous
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cancelBtn.widthAnchor.constraint(equalToConstant: 26),
            cancelBtn.heightAnchor.constraint(equalToConstant: 26)
        ])

        // White record circle icon on red CTA button (avoids red-on-red clash)
        let startBtn = CaptureHoverButton(title: "开始录制") { [weak self] in self?.onStartRecord?() }
        startBtn.image = Self.whiteRecordDotIcon()
        startBtn.imagePosition = .imageLeading
        startBtn.imageHugsTitle = true
        startBtn.font = .systemFont(ofSize: 11.5, weight: .semibold)
        startBtn.contentTintColor = .white
        startBtn.layer?.cornerRadius = 8
        startBtn.layer?.cornerCurve = .continuous
        startBtn.persistentBackgroundColor = NSColor(hex: 0xDC2626).cgColor
        startBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            startBtn.widthAnchor.constraint(equalToConstant: 90),
            startBtn.heightAnchor.constraint(equalToConstant: 27)
        ])

        let stack = NSStackView(views: [mp4Btn, gifBtn, audioBtn, CaptureHUDStyle.makeSeparator(), cancelBtn, startBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        refreshUI()
    }

    private func makeOption(_ title: String, width: CGFloat, action: @escaping () -> Void) -> CaptureHoverButton {
        let btn = CaptureHoverButton(title: title, onAction: action)
        btn.font = .systemFont(ofSize: 11, weight: .medium)
        btn.contentTintColor = CaptureHUDStyle.primaryInk
        btn.layer?.cornerRadius = 6.5
        btn.layer?.cornerCurve = .continuous
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: width),
            btn.heightAnchor.constraint(equalToConstant: 24)
        ])
        return btn
    }

    private func refreshUI() {
        let isMP4 = (recordingFormat == .mp4)
        mp4Btn.persistentBackgroundColor = isMP4 ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
        mp4Btn.contentTintColor = isMP4 ? CaptureHUDStyle.activeInk : CaptureHUDStyle.primaryInk
        gifBtn.persistentBackgroundColor = !isMP4 ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
        gifBtn.contentTintColor = !isMP4 ? CaptureHUDStyle.activeInk : CaptureHUDStyle.primaryInk
        audioBtn.isEnabled = isMP4
        audioBtn.alphaValue = isMP4 ? 1.0 : 0.4
        let audioOn = isMP4 && captureSystemAudio
        let speakerCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        let speakerSymbol = audioOn ? "speaker.wave.2.fill" : "speaker.slash"
        audioBtn.image = NSImage(systemSymbolName: speakerSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(speakerCfg)
        audioBtn.persistentBackgroundColor = audioOn
            ? CaptureHUDStyle.activeFill.cgColor
            : NSColor.clear.cgColor
        audioBtn.contentTintColor = audioOn ? CaptureHUDStyle.activeInk : CaptureHUDStyle.secondaryInk
    }

    private static func whiteRecordDotIcon() -> NSImage {
        NSImage(size: NSSize(width: 13, height: 13), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1.5, dy: 1.5))
            ctx.fillEllipse(in: rect.insetBy(dx: 4.0, dy: 4.0))
            return true
        }
    }
}

// MARK: - Inline QR / Barcode Floating Action Pill

@MainActor
final class CaptureInlineBarcodeBubble: NSView {
    var onActionCompleted: (() -> Void)?

    private let effectView = NSVisualEffectView()
    private let stack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        CaptureHUDStyle.applyShadow(to: self)
        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        CaptureHUDStyle.apply(to: effectView, radius: 10, borderColor: CaptureHUDStyle.accentColor.withAlphaComponent(0.45))
        addSubview(effectView)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func configure(hits: [CaptureBarcodeHit]) -> NSSize? {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        guard let first = hits.first else {
            return nil
        }

        let iconName = first.wifi != nil ? "wifi" : (first.url != nil ? "link" : "qrcode")
        let iconView = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        iconView.contentTintColor = CaptureHUDStyle.accentColor
        stack.addArrangedSubview(iconView)

        let summaryText = first.wifi.map { "Wi-Fi · \($0.ssid)" } ?? first.url?.host ?? first.payload
        let label = NSTextField(labelWithString: summaryText)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = CaptureHUDStyle.primaryInk
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        stack.addArrangedSubview(label)

        if hits.count > 1 {
            let more = NSTextField(labelWithString: "+\(hits.count - 1)")
            more.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            more.textColor = CaptureHUDStyle.secondaryInk
            stack.addArrangedSubview(more)
        }

        if let url = first.url {
            stack.addArrangedSubview(makePillButton("打开", primary: true) { [weak self] in
                NSWorkspace.shared.open(url)
                self?.onActionCompleted?()
            })
            stack.addArrangedSubview(makePillButton("复制", primary: false) { [weak self] in
                self?.copyAndFinish(first.payload, toast: "已复制链接")
            })
        } else if let pwd = first.wifi?.password, !pwd.isEmpty {
            stack.addArrangedSubview(makePillButton("复制密码", primary: true) { [weak self] in
                self?.copyAndFinish(pwd, toast: "已复制 Wi-Fi 密码")
            })
        } else {
            stack.addArrangedSubview(makePillButton("复制内容", primary: true) { [weak self] in
                self?.copyAndFinish(first.payload, toast: "已复制二维码内容")
            })
        }

        layoutSubtreeIfNeeded()
        let width = min(380, max(160, stack.fittingSize.width + 20))
        return NSSize(width: width, height: 32)
    }

    private func makePillButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> CaptureHoverButton {
        let btn = CaptureHoverButton(title: title, onAction: action)
        btn.font = .systemFont(ofSize: 11, weight: .semibold)
        btn.contentTintColor = primary ? CaptureHUDStyle.primaryButtonInk : CaptureHUDStyle.primaryInk
        btn.layer?.cornerRadius = 6
        btn.persistentBackgroundColor = primary
            ? CaptureHUDStyle.primaryButtonFill.cgColor
            : CaptureHUDStyle.secondaryPillFill.cgColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 21),
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 42)
        ])
        return btn
    }

    private func copyAndFinish(_ text: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: toast, icon: "qrcode", tint: BenchTheme.capture)
        )
        onActionCompleted?()
    }
}

// MARK: - Clean NSTextView-based Inline Text & Callout Tag Editor (Lark / MSnip style)

@MainActor
private final class CanvasInlineTextView: NSTextView {
    var placeholderText: String = "输入文字"
    var placeholderColor: NSColor = NSColor(hex: 0x4C6075, alpha: 0.50)
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onTextMutated: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholderText.isEmpty, let font = self.font {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: placeholderColor
            ]
            let pad = textContainer?.lineFragmentPadding ?? 2
            let origin = NSPoint(x: textContainerOrigin.x + pad, y: textContainerOrigin.y)
            (placeholderText as NSString).draw(at: origin, withAttributes: attrs)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        onTextMutated?()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if flags.contains(.shift) {
                super.insertNewline(nil)
            } else {
                onCommit?()
            }
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
final class CaptureInlineTextEditorView: NSView {
    override var isFlipped: Bool { true }

    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    var stringValue: String {
        get { textView.string }
        set {
            textView.string = newValue
            relayoutToFit()
        }
    }

    private let anchorPoint: CGPoint
    private let hostBounds: CGRect
    private var tool: CaptureTool
    private var colorHex: UInt32
    private var fontSize: CGFloat
    private var textStyle: CaptureTextStyle

    private let chromeView = InlineTextChromeBackdropView()
    private let textView: CanvasInlineTextView

    init(
        anchorPoint: CGPoint,
        hostBounds: CGRect,
        tool: CaptureTool,
        initialText: String,
        colorHex: UInt32,
        fontSize: CGFloat,
        textStyle: CaptureTextStyle
    ) {
        self.anchorPoint = anchorPoint
        self.hostBounds = hostBounds
        self.tool = tool
        self.colorHex = colorHex
        self.fontSize = fontSize
        self.textStyle = textStyle

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        self.textView = CanvasInlineTextView(frame: .zero, textContainer: container)

        super.init(frame: .zero)
        wantsLayer = true
        CaptureHUDStyle.applyShadow(to: self)

        addSubview(chromeView)

        textView.string = initialText
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.onCommit = { [weak self] in self?.onCommit?() }
        textView.onCancel = { [weak self] in self?.onCancel?() }
        textView.onTextMutated = { [weak self] in self?.relayoutToFit() }
        addSubview(textView)

        updateAppearance(colorHex: colorHex, fontSize: fontSize, textStyle: textStyle)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func focusInWindow() {
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    func updateAppearance(colorHex: UInt32, fontSize: CGFloat, textStyle: CaptureTextStyle) {
        self.colorHex = colorHex
        self.fontSize = fontSize
        self.textStyle = textStyle

        let swatch = CaptureColorSwatch(hex: colorHex, name: "")
        let resolvedFontSize = (tool == .tag) ? max(12, fontSize * 0.72) : fontSize
        let font = NSFont.systemFont(ofSize: resolvedFontSize, weight: .semibold)
        let isFilled = (tool == .tag || textStyle == .capsule)
        let ink: NSColor = isFilled ? swatch.contrastingInkNSColor : swatch.nsColor

        textView.font = font
        textView.textColor = ink
        textView.insertionPointColor = ink
        textView.typingAttributes = [.font: font, .foregroundColor: ink]
        if !textView.string.isEmpty {
            textView.textStorage?.setAttributes(
                [.font: font, .foregroundColor: ink],
                range: NSRange(location: 0, length: (textView.string as NSString).length)
            )
        }

        textView.placeholderText = (tool == .tag) ? "输入标签" : "输入文字"
        if isFilled {
            textView.placeholderColor = ink.withAlphaComponent(0.55)
        } else if swatch.luminance > 0.85 {
            textView.placeholderColor = NSColor.white.withAlphaComponent(0.55)
        } else {
            textView.placeholderColor = NSColor(hex: 0x4C6075, alpha: 0.52)
        }

        let padX: CGFloat = (tool == .tag || textStyle == .capsule) ? 10 : 8
        let padY: CGFloat = (tool == .tag) ? 5 : 5
        textView.textContainerInset = NSSize(width: padX, height: padY)

        chromeView.configure(tool: tool, swatch: swatch, textStyle: textStyle)
        relayoutToFit()
        textView.needsDisplay = true
    }

    private func relayoutToFit() {
        let resolvedFontSize = (tool == .tag) ? max(12, fontSize * 0.72) : fontSize
        let font = NSFont.systemFont(ofSize: resolvedFontSize, weight: .semibold)
        let tailW: CGFloat = (tool == .tag) ? 8 : 0
        let padX = textView.textContainerInset.width
        let padY = textView.textContainerInset.height
        let maxAvailW = max(120, hostBounds.width - 16)
        let maxTextW = max(80, maxAvailW - tailW - padX * 2)

        textView.textContainer?.containerSize = NSSize(width: maxTextW, height: CGFloat.greatestFiniteMagnitude)

        let measuredW: CGFloat
        let measuredH: CGFloat
        if textView.string.isEmpty {
            let phSize = (textView.placeholderText as NSString).size(withAttributes: [.font: font])
            measuredW = ceil(phSize.width) + 6
            measuredH = ceil(phSize.height)
        } else if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            measuredW = ceil(used.width) + 6
            measuredH = max(ceil(font.ascender - font.descender + font.leading), ceil(used.height))
        } else {
            let sz = (textView.string as NSString).size(withAttributes: [.font: font])
            measuredW = ceil(sz.width) + 6
            measuredH = ceil(sz.height)
        }

        let minPillW: CGFloat = (tool == .tag) ? 84 : 92
        let pillW = min(maxAvailW - tailW, max(minPillW, measuredW + padX * 2 + 8))
        let boxH = max(28, measuredH + padY * 2)
        let boxW = tailW + pillW

        var originX: CGFloat
        var originY: CGFloat
        if tool == .tag {
            originX = anchorPoint.x
            originY = anchorPoint.y - boxH * 0.5
        } else {
            originX = anchorPoint.x - padX
            originY = anchorPoint.y - padY
        }

        originX = min(max(hostBounds.minX + 6, originX), hostBounds.maxX - boxW - 6)
        originY = min(max(hostBounds.minY + 6, originY), hostBounds.maxY - boxH - 6)

        self.frame = NSRect(x: round(originX), y: round(originY), width: ceil(boxW), height: ceil(boxH))
        chromeView.frame = bounds
        chromeView.needsDisplay = true
        textView.frame = NSRect(x: tailW, y: -1.5, width: ceil(pillW), height: ceil(boxH) + 2)
    }
}

@MainActor
private final class InlineTextChromeBackdropView: NSView {
    override var isFlipped: Bool { true }

    private var tool: CaptureTool = .text
    private var swatch: CaptureColorSwatch = CaptureColorSwatch.presets[0]
    private var textStyle: CaptureTextStyle = .plain

    func configure(tool: CaptureTool, swatch: CaptureColorSwatch, textStyle: CaptureTextStyle) {
        self.tool = tool
        self.swatch = swatch
        self.textStyle = textStyle
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if tool == .tag {
            let tailW: CGFloat = 8
            let pillRect = CGRect(x: tailW, y: 0.75, width: max(12, bounds.width - tailW - 0.75), height: max(12, bounds.height - 1.5))
            let r = min(7, pillRect.height * 0.35)
            let midY = bounds.midY
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0.75, y: midY))
            path.addLine(to: CGPoint(x: pillRect.minX, y: max(pillRect.minY + r, midY - 5.5)))
            path.addLine(to: CGPoint(x: pillRect.minX, y: pillRect.minY + r))
            path.addArc(tangent1End: CGPoint(x: pillRect.minX, y: pillRect.minY), tangent2End: CGPoint(x: pillRect.minX + r, y: pillRect.minY), radius: r)
            path.addLine(to: CGPoint(x: pillRect.maxX - r, y: pillRect.minY))
            path.addArc(tangent1End: CGPoint(x: pillRect.maxX, y: pillRect.minY), tangent2End: CGPoint(x: pillRect.maxX, y: pillRect.minY + r), radius: r)
            path.addLine(to: CGPoint(x: pillRect.maxX, y: pillRect.maxY - r))
            path.addArc(tangent1End: CGPoint(x: pillRect.maxX, y: pillRect.maxY), tangent2End: CGPoint(x: pillRect.maxX - r, y: pillRect.maxY), radius: r)
            path.addLine(to: CGPoint(x: pillRect.minX + r, y: pillRect.maxY))
            path.addArc(tangent1End: CGPoint(x: pillRect.minX, y: pillRect.maxY), tangent2End: CGPoint(x: pillRect.minX, y: pillRect.maxY - r), radius: r)
            path.addLine(to: CGPoint(x: pillRect.minX, y: min(pillRect.maxY - r, midY + 5.5)))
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
            return
        }

        if textStyle == .capsule {
            let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
            let path = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.setFillColor(swatch.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            if swatch.luminance > 0.72 {
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
                ctx.setLineWidth(1.0)
                ctx.addPath(path)
                ctx.strokePath()
            }
            return
        }

        // Plain / Outlined: clean Lark / MSnip rounded editing card (crisp separation from dense text underneath)
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        let fill: NSColor = swatch.luminance > 0.85
            ? NSColor(hex: 0x1B222D, alpha: 0.84)
            : NSColor.white.withAlphaComponent(0.92)
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(CaptureHUDStyle.accentColor.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(1.4)
        ctx.addPath(path)
        ctx.strokePath()
    }
}
