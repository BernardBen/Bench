import AppKit
import CoreGraphics
import Foundation

/// Inline annotation canvas mounted over a pinned screenshot (`CapturePinContentView`)
/// paired with a floating `CaptureToolbarView` panel so users can re-edit pinned screenshots
/// in place without taking a second screenshot (Lark-style).
@MainActor
final class CapturePinAnnotationOverlay: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private let baseImage: CGImage
    private let scaleFactor: CGFloat

    var onCommitAndCopy: ((CGImage) -> Void)?
    var onCommitAndSave: ((CGImage) -> Void)?
    var onCommitOnly: ((CGImage) -> Void)?
    var onCancel: (() -> Void)?
    var onRequestOCR: ((CGImage) -> Void)?
    var onRequestTranslate: ((CGImage) -> Void)?

    private var document = CaptureAnnotationDocument()
    private let redactionCache = CaptureRedactionCache()
    private var activeTool: CaptureTool? = .rectangle
    private var activeColorHex: UInt32 = CaptureColorSwatch.presets[0].hex
    private var activeSizePreset: CaptureSizePreset = CaptureSizePreset.nearest(to: CGFloat(Defaults.captureDefaultLineWidth))
    private var activeStepStyle: CaptureStepBadgeStyle = .circle
    private var activeTextStyle: CaptureTextStyle = .plain
    private var activeRedactShape: CaptureRedactShape = .brush

    private var draftAnnotation: CaptureAnnotation?
    private var inlineTextField: CaptureInlineTextEditorView?
    private var inlineTextOrigin: CGPoint = .zero
    private var inlineEditingTool: CaptureTool = .text

    private var toolbarPanel: NSPanel?
    private var toolbarView: CaptureToolbarView?
    private var windowMoveObserver: NSObjectProtocol?

    init(frame frameRect: NSRect, baseImage: CGImage, scaleFactor: CGFloat) {
        self.baseImage = baseImage
        self.scaleFactor = max(1.0, scaleFactor)
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func presentToolbar(attachedTo hostWindow: NSWindow) {
        let tb = CaptureToolbarView(frame: NSRect(origin: .zero, size: CaptureToolbarView.primarySize))
        tb.selectedSizePreset = activeSizePreset
        tb.selectedColorHex = activeColorHex
        tb.selectedTool = activeTool

        tb.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitInlineTextIfNeeded()
            self.activeTool = tool
            self.needsDisplay = true
        }
        tb.onSelectColor = { [weak self] hex in
            self?.activeColorHex = hex
            self?.refreshInlineTextAppearance()
        }
        tb.onSelectSizePreset = { [weak self] preset in
            self?.activeSizePreset = preset
            Defaults.captureDefaultLineWidth = Double(preset.strokeWidth)
            self?.refreshInlineTextAppearance()
        }
        tb.onSelectStepStyle = { [weak self] style in self?.activeStepStyle = style }
        tb.onSelectTextStyle = { [weak self] style in
            self?.activeTextStyle = style
            self?.refreshInlineTextAppearance()
        }
        tb.onSelectRedactShape = { [weak self] shape in self?.activeRedactShape = shape }
        tb.onUndo = { [weak self] in self?.performUndo() }
        tb.onRedo = { [weak self] in self?.performRedo() }
        tb.onRedactPrivacy = { [weak self] in self?.performPrivacyRedaction() }
        tb.onOCR = { [weak self] in
            guard let self, let img = self.compositedImage() else { return }
            self.onCommitOnly?(img)
            self.onRequestOCR?(img)
        }
        tb.onTranslate = { [weak self] in
            guard let self, let img = self.compositedImage() else { return }
            self.onCommitOnly?(img)
            self.onRequestTranslate?(img)
        }
        tb.onPin = { [weak self] in
            guard let self, let img = self.compositedImage() else { return }
            self.onCommitOnly?(img)
        }
        tb.onSave = { [weak self] in
            guard let self, let img = self.compositedImage() else { return }
            self.onCommitAndSave?(img)
        }
        tb.onCopy = { [weak self] in
            guard let self, let img = self.compositedImage() else { return }
            self.onCommitAndCopy?(img)
        }
        tb.onCancel = { [weak self] in
            self?.onCancel?()
        }
        tb.onSizePreferenceChanged = { [weak self, weak hostWindow] in
            guard let self, let hostWindow else { return }
            self.repositionToolbar(attachedTo: hostWindow)
        }

        let size = tb.preferredSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: hostWindow.level.rawValue + 1)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = tb

        self.toolbarView = tb
        self.toolbarPanel = panel
        repositionToolbar(attachedTo: hostWindow)
        panel.orderFrontRegardless()
        hostWindow.makeKey()
        hostWindow.makeFirstResponder(self)

        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: hostWindow,
            queue: .main
        ) { [weak self, weak hostWindow] _ in
            Task { @MainActor [weak self, weak hostWindow] in
                guard let self, let hostWindow else { return }
                self.repositionToolbar(attachedTo: hostWindow)
            }
        }
    }

    func teardown() {
        commitInlineTextIfNeeded()
        if let windowMoveObserver {
            NotificationCenter.default.removeObserver(windowMoveObserver)
            self.windowMoveObserver = nil
        }
        toolbarPanel?.orderOut(nil)
        toolbarPanel?.contentView = nil
        toolbarPanel = nil
        toolbarView = nil
        redactionCache.removeAll()
    }

    private func repositionToolbar(attachedTo hostWindow: NSWindow) {
        guard let panel = toolbarPanel, let tb = toolbarView else { return }
        let size = tb.preferredSize
        let screen = hostWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        var x = hostWindow.frame.midX - size.width * 0.5
        x = min(max(visible.minX + 8, x), visible.maxX - size.width - 8)
        var y = hostWindow.frame.minY - size.height - 10
        if y < visible.minY + 8 {
            y = min(visible.maxY - size.height - 8, hostWindow.frame.maxY + 10)
        }
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
    }

    func compositedImage() -> CGImage? {
        commitInlineTextIfNeeded()
        guard bounds.width > 0, bounds.height > 0 else { return baseImage }
        return CaptureAnnotationRenderer.renderComposite(
            baseImage: baseImage,
            selectionRect: bounds,
            viewSize: bounds.size,
            annotations: document.items,
            redactionCache: redactionCache
        ) ?? baseImage
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        var items = document.items
        if let draft = draftAnnotation {
            items.append(draft)
        }
        guard !items.isEmpty else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)
        CaptureAnnotationRenderer.drawAnnotations(
            items,
            in: ctx,
            backingImage: baseImage,
            viewSize: bounds.size,
            redactionCache: redactionCache
        )
        ctx.restoreGState()
    }

    // MARK: - Mouse & Keyboard

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        commitInlineTextIfNeeded()
        guard let tool = activeTool else {
            window?.performDrag(with: event)
            return
        }
        let pt = clampPoint(convert(event.locationInWindow, from: nil))

        if tool == .stepBadge {
            let badge = CaptureAnnotation(
                tool: .stepBadge,
                start: pt,
                colorHex: activeColorHex,
                lineWidth: activeSizePreset.strokeWidth,
                stepNumber: document.nextStepNumber,
                stepBadgeStyle: activeStepStyle
            )
            document.commit(badge)
            syncHistory()
            needsDisplay = true
            return
        }

        if tool == .text || tool == .tag {
            beginInlineText(at: pt, tool: tool)
            return
        }

        let isBrushRedact = (tool == .mosaic || tool == .blur) && activeRedactShape == .brush
        let draft = CaptureAnnotation(
            tool: tool,
            start: pt,
            end: pt,
            points: (tool.isFreehand || isBrushRedact) ? [pt] : [],
            colorHex: activeColorHex,
            lineWidth: activeSizePreset.strokeWidth,
            redactShape: activeRedactShape
        )
        draftAnnotation = draft
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var draft = draftAnnotation else { return }
        let pt = clampPoint(convert(event.locationInWindow, from: nil))
        let isBrushRedact = (draft.tool == .mosaic || draft.tool == .blur) && draft.redactShape == .brush
        if draft.tool.isFreehand || isBrushRedact {
            if let last = draft.points.last, hypot(pt.x - last.x, pt.y - last.y) >= 2.0 {
                draft.points.append(pt)
            }
        } else {
            draft.end = pt
        }
        draftAnnotation = draft
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let draft = draftAnnotation else { return }
        draftAnnotation = nil
        let isBrushRedact = (draft.tool == .mosaic || draft.tool == .blur) && draft.redactShape == .brush
        let valid: Bool
        if draft.tool.isFreehand || isBrushRedact {
            valid = draft.points.count >= 2
        } else {
            valid = hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y) >= 3
        }
        if valid {
            document.commit(draft)
            syncHistory()
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 53 { // Esc
            if inlineTextField != nil {
                cancelInlineText()
            } else {
                onCancel?()
            }
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return
            if let img = compositedImage() {
                onCommitAndCopy?(img)
            }
            return
        }
        if flags.contains(.command), key == "z" {
            if flags.contains(.shift) { performRedo() } else { performUndo() }
            return
        }
        if flags.contains(.command), key == "s" {
            if let img = compositedImage() { onCommitAndSave?(img) }
            return
        }
        if flags.contains(.command), key == "c" {
            if let img = compositedImage() { onCommitAndCopy?(img) }
            return
        }
        if flags.intersection([.command, .control]).isEmpty,
           let digit = Int(key), (1...8).contains(digit) {
            toolbarView?.selectPrimarySlotIndex(digit - 1)
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - Inline text

    private func beginInlineText(at point: CGPoint, tool: CaptureTool) {
        commitInlineTextIfNeeded()
        inlineTextOrigin = point
        inlineEditingTool = tool
        let editor = CaptureInlineTextEditorView(
            anchorPoint: point,
            hostBounds: bounds,
            tool: tool,
            initialText: "",
            colorHex: activeColorHex,
            fontSize: activeSizePreset.fontSize,
            textStyle: activeTextStyle
        )
        editor.onCommit = { [weak self] in self?.commitInlineTextIfNeeded() }
        editor.onCancel = { [weak self] in self?.cancelInlineText() }
        addSubview(editor)
        inlineTextField = editor
        editor.focusInWindow()
    }

    private func refreshInlineTextAppearance() {
        inlineTextField?.updateAppearance(
            colorHex: activeColorHex,
            fontSize: activeSizePreset.fontSize,
            textStyle: activeTextStyle
        )
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineTextIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineText()
            return true
        }
        return false
    }

    private func commitInlineTextIfNeeded() {
        guard let tf = inlineTextField else { return }
        let text = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        tf.removeFromSuperview()
        inlineTextField = nil
        if !text.isEmpty {
            let item = CaptureAnnotation(
                tool: inlineEditingTool,
                start: inlineTextOrigin,
                colorHex: activeColorHex,
                lineWidth: activeSizePreset.strokeWidth,
                text: text,
                textStyle: activeTextStyle
            )
            document.commit(item)
            syncHistory()
            needsDisplay = true
        }
        window?.makeFirstResponder(self)
    }

    private func cancelInlineText() {
        inlineTextField?.removeFromSuperview()
        inlineTextField = nil
        window?.makeFirstResponder(self)
    }

    // MARK: - History & Privacy Redaction

    private func performUndo() {
        if document.undo() {
            syncHistory()
            needsDisplay = true
        }
    }

    private func performRedo() {
        if document.redo() {
            syncHistory()
            needsDisplay = true
        }
    }

    private func syncHistory() {
        toolbarView?.canUndo = document.canUndo
        toolbarView?.canRedo = document.canRedo
    }

    private func performPrivacyRedaction() {
        let img = baseImage
        let viewBounds = bounds
        Task { @MainActor [weak self] in
            let boxes = await CaptureVisionService.detectSensitiveNormalizedRects(in: img)
            guard let self else { return }
            let items = boxes.map { nr -> CaptureAnnotation in
                let r = CGRect(
                    x: viewBounds.minX + nr.minX * viewBounds.width,
                    y: viewBounds.minY + nr.minY * viewBounds.height,
                    width: nr.width * viewBounds.width,
                    height: nr.height * viewBounds.height
                ).insetBy(dx: -2, dy: -2).intersection(viewBounds)
                return CaptureAnnotation(
                    tool: .mosaic,
                    start: CGPoint(x: r.minX, y: r.minY),
                    end: CGPoint(x: r.maxX, y: r.maxY),
                    lineWidth: CaptureSizePreset.medium.strokeWidth,
                    redactShape: .rect
                )
            }
            if !items.isEmpty {
                self.document.commitBatch(items)
                self.syncHistory()
                self.needsDisplay = true
            }
        }
    }

    private func clampPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(max(bounds.minX, pt.x), bounds.maxX), y: min(max(bounds.minY, pt.y), bounds.maxY))
    }
}
