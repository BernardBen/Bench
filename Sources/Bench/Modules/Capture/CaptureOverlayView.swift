import AppKit
import CoreGraphics
import Foundation

/// Fullscreen capture overlay coordinator: manages region picking/auto-snap, mode switching
/// (screenshot / long-shot / record), annotation creation & live editing, and inline QR actions.
/// Frozen screen backdrop is rendered on a GPU-backed sibling CALayer (`CaptureOverlayController`).
@MainActor
final class CaptureOverlayView: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    let frameSnapshot: CapturedDisplayFrame
    let detector: CaptureRegionDetector

    var autoSnapEnabled: Bool
    var onCopyRequested: ((CGImage, CGFloat) -> Void)?
    var onSaveRequested: ((CGImage, CGFloat) -> Void)?
    var onPinRequested: ((CGImage, CGFloat, NSRect) -> Void)?
    var onOCRRequested: ((CGImage, CGFloat, NSRect) -> Void)?
    var onTranslateRequested: ((CGImage, CGFloat, CaptureResultInitialMode) -> Void)?
    var onLongShotRequested: ((NSScreen, NSRect) -> Void)?
    var onRecordRequested: ((NSScreen, NSRect, CaptureRecordingFormat, Bool) -> Void)?
    var onRecordingConfigChanged: ((CaptureRecordingFormat, Bool) -> Void)?
    var onColorCopied: ((String) -> Void)?
    var onCancelRequested: (() -> Void)?

    private var document = CaptureAnnotationDocument()
    private let redactionCache = CaptureRedactionCache()
    private var activeTool: CaptureTool?
    private var activeColorHex: UInt32 = CaptureColorSwatch.presets[0].hex
    private var activeSizePreset: CaptureSizePreset = CaptureSizePreset.nearest(to: CGFloat(Defaults.captureDefaultLineWidth))
    private var activeStepStyle: CaptureStepBadgeStyle = .circle
    private var activeTextStyle: CaptureTextStyle = .plain
    private var activeRedactShape: CaptureRedactShape = .brush
    private var sessionMode: CaptureSessionMode = .screenshot

    private var selectionRect: CGRect?
    private var selectedAnnotationIndex: Int?
    private var snapCandidates: [CaptureSnapCandidate] = []
    private var snapLayerIndex: Int = 0
    private var hoverPoint: CGPoint = .zero
    private var sampledColor: CaptureSampledColor?
    private var isSpaceHeld = false
    private var lastDragPoint: CGPoint = .zero

    private enum AnnotationDragKind {
        case move
        case startPoint
        case endPoint
        case rectCorner(CaptureSelectionHandle)
    }

    private enum InteractionMode {
        case idle
        case creatingSelection(origin: CGPoint)
        case movingSelection(offset: CGPoint)
        case resizingSelection(handle: CaptureSelectionHandle, original: CGRect)
        case drawingAnnotation(CaptureAnnotation)
        case editingAnnotation(index: Int, kind: AnnotationDragKind, original: CaptureAnnotation, hasPushedUndo: Bool)
    }

    private var mode: InteractionMode = .idle
    private let topModeBar = CaptureTopModeBar(frame: NSRect(origin: .zero, size: CaptureTopModeBar.barSize))
    private let toolbar = CaptureToolbarView(frame: NSRect(origin: .zero, size: CaptureToolbarView.primarySize))
    private let recordStartBar: CaptureRecordStartBar
    private let barcodeBubble = CaptureInlineBarcodeBubble(frame: .zero)
    private let hoverTooltip = CaptureHoverTooltipView(frame: .zero)

    private var barcodeScanTask: Task<Void, Never>?
    private var privacyScanTask: Task<Void, Never>?
    private var resignKeyObserver: NSObjectProtocol?

    private var inlineTextField: NSTextField?
    private var inlineTextOrigin: CGPoint = .zero
    private var inlineEditingTool: CaptureTool = .text
    private var inlineEditingExistingIndex: Int?

    init(
        frame frameRect: NSRect,
        snapshot: CapturedDisplayFrame,
        autoSnapEnabled: Bool,
        initialRecordingFormat: CaptureRecordingFormat,
        initialRecordingAudio: Bool
    ) {
        self.frameSnapshot = snapshot
        self.detector = CaptureRegionDetector(screen: snapshot.screen)
        self.autoSnapEnabled = autoSnapEnabled
        self.recordStartBar = CaptureRecordStartBar(
            frame: NSRect(origin: .zero, size: CaptureRecordStartBar.barSize),
            initialFormat: initialRecordingFormat,
            initialAudio: initialRecordingAudio
        )
        super.init(frame: frameRect)
        wantsLayer = true

        setupSubbars()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    deinit {
        barcodeScanTask?.cancel()
        privacyScanTask?.cancel()
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
    }

    private func setupSubbars() {
        topModeBar.onSelectMode = { [weak self] mode in
            self?.setSessionMode(mode)
        }
        topModeBar.onHoverTooltip = { [weak self] info, anchor in
            self?.updateHoverTooltip(info: info, anchorView: anchor)
        }
        addSubview(topModeBar)
        layoutTopModeBar()

        recordStartBar.isHidden = true
        recordStartBar.onFormatChanged = { [weak self] fmt in
            guard let self else { return }
            self.onRecordingConfigChanged?(fmt, self.recordStartBar.captureSystemAudio)
        }
        recordStartBar.onSystemAudioChanged = { [weak self] audio in
            guard let self else { return }
            self.onRecordingConfigChanged?(self.recordStartBar.recordingFormat, audio)
        }
        recordStartBar.onStartRecord = { [weak self] in self?.startRecordInSelection() }
        recordStartBar.onCancel = { [weak self] in self?.onCancelRequested?() }
        addSubview(recordStartBar)

        toolbar.isHidden = true
        toolbar.selectedSizePreset = activeSizePreset
        toolbar.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitInlineTextIfNeeded()
            self.activeTool = tool
            if tool != nil {
                self.selectedAnnotationIndex = nil
                self.toolbar.inspectedTool = nil
            }
            self.updateCursor(at: self.hoverPoint)
            self.needsDisplay = true
        }
        toolbar.onSizePreferenceChanged = { [weak self] in self?.layoutActiveActionBars() }
        toolbar.onSelectColor = { [weak self] hex in
            guard let self else { return }
            self.activeColorHex = hex
            self.refreshInlineTextAppearance()
            if let idx = self.selectedAnnotationIndex {
                self.document.update(at: idx) { $0.colorHex = hex }
                self.syncToolbarHistory()
                self.needsDisplay = true
            }
        }
        toolbar.onSelectSizePreset = { [weak self] preset in
            guard let self else { return }
            self.activeSizePreset = preset
            Defaults.captureDefaultLineWidth = Double(preset.strokeWidth)
            self.refreshInlineTextAppearance()
            if let idx = self.selectedAnnotationIndex {
                self.document.update(at: idx) { $0.lineWidth = preset.strokeWidth }
                self.syncToolbarHistory()
            }
            self.needsDisplay = true
        }
        toolbar.onSelectStepStyle = { [weak self] style in
            guard let self else { return }
            self.activeStepStyle = style
            if let idx = self.selectedAnnotationIndex, self.document.items.indices.contains(idx),
               self.document.items[idx].tool == .stepBadge {
                self.document.update(at: idx) { $0.stepBadgeStyle = style }
                self.syncToolbarHistory()
                self.needsDisplay = true
            }
        }
        toolbar.onSelectTextStyle = { [weak self] style in
            guard let self else { return }
            self.activeTextStyle = style
            self.refreshInlineTextAppearance()
            if let idx = self.selectedAnnotationIndex, self.document.items.indices.contains(idx),
               self.document.items[idx].tool == .text {
                self.document.update(at: idx) { $0.textStyle = style }
                self.syncToolbarHistory()
                self.needsDisplay = true
            }
        }
        toolbar.onSelectRedactShape = { [weak self] shape in
            self?.activeRedactShape = shape
            self?.needsDisplay = true
        }
        toolbar.onUndo = { [weak self] in self?.performUndo() }
        toolbar.onRedo = { [weak self] in self?.performRedo() }
        toolbar.onRedactPrivacy = { [weak self] in self?.performOneClickPrivacyRedaction() }
        toolbar.onOCR = { [weak self] in self?.exportForOCR() }
        toolbar.onTranslate = { [weak self] in self?.exportForTranslation(mode: .translateInPlace) }
        toolbar.onPin = { [weak self] in self?.exportForPin() }
        toolbar.onSave = { [weak self] in self?.exportSelection(saveToDisk: true) }
        toolbar.onCopy = { [weak self] in self?.exportSelection(saveToDisk: false) }
        toolbar.onCancel = { [weak self] in self?.onCancelRequested?() }
        toolbar.onHoverTooltip = { [weak self] info, anchor in
            self?.updateHoverTooltip(info: info, anchorView: anchor)
        }
        addSubview(toolbar)

        barcodeBubble.isHidden = true
        barcodeBubble.onActionCompleted = { [weak self] in self?.onCancelRequested?() }
        addSubview(barcodeBubble)

        hoverTooltip.isHidden = true
        addSubview(hoverTooltip)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        guard let window else { return }

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSpaceHeld = false }
        }

        layoutTopModeBar()
        let localPoint = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        if bounds.contains(localPoint) {
            hoverPoint = localPoint
            sampledColor = ScreenCaptureService.sampleColor(
                in: frameSnapshot.image,
                logicalPoint: localPoint,
                viewSize: bounds.size
            )
            refreshSnapCandidates(at: localPoint)
            updateCursor(at: localPoint)
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    // MARK: - Unified Mode & Bar State Machine

    private func setSessionMode(_ newMode: CaptureSessionMode) {
        sessionMode = newMode
        topModeBar.selectedMode = newMode
        updateHoverTooltip(info: nil, anchorView: nil)
        applySelectionAndModeUI()
    }

    private func applySelectionAndModeUI() {
        guard selectionRect != nil else {
            toolbar.isHidden = true
            recordStartBar.isHidden = true
            hideBarcodeBubble()
            return
        }

        switch sessionMode {
        case .longShot:
            startLongShotInSelection()
        case .record:
            commitInlineTextIfNeeded()
            privacyScanTask?.cancel()
            activeTool = nil
            selectedAnnotationIndex = nil
            toolbar.selectedTool = nil
            toolbar.inspectedTool = nil
            toolbar.isHidden = true
            hideBarcodeBubble()
            recordStartBar.isHidden = false
            layoutActiveActionBars()
            needsDisplay = true
        case .screenshot:
            recordStartBar.isHidden = true
            toolbar.isHidden = false
            layoutActiveActionBars()
            scheduleInlineBarcodeScan()
            needsDisplay = true
        }
    }

    private func layoutTopModeBar() {
        let size = CaptureTopModeBar.barSize
        topModeBar.frame = NSRect(x: round((bounds.width - size.width) * 0.5), y: 28, width: size.width, height: size.height)
    }

    private func layoutActiveActionBars() {
        guard let sel = selectionRect else { return }
        let margin: CGFloat = 8

        if !toolbar.isHidden {
            let size = toolbar.preferredSize
            var x = sel.maxX - size.width
            x = min(max(margin, x), bounds.width - size.width - margin)
            var y = sel.maxY + 8
            if y + size.height > bounds.height - margin {
                y = max(margin, sel.minY - size.height - 8)
            }
            toolbar.frame = NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
            toolbar.needsLayout = true
        }

        if !recordStartBar.isHidden {
            let size = CaptureRecordStartBar.barSize
            var x = sel.midX - size.width * 0.5
            x = min(max(margin, x), bounds.width - size.width - margin)
            var y = sel.maxY + 10
            if y + size.height > bounds.height - margin {
                y = max(margin, sel.minY - size.height - 10)
            }
            recordStartBar.frame = NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
        }

        layoutBarcodeBubble()
    }

    private func updateHoverTooltip(info: CaptureTooltipInfo?, anchorView: NSView?) {
        guard let info, let anchorView else {
            hoverTooltip.isHidden = true
            return
        }
        let tipSize = hoverTooltip.configure(info)
        let anchorRect = convert(anchorView.bounds, from: anchorView)
        let margin: CGFloat = 8
        let x = min(max(margin, anchorRect.midX - tipSize.width * 0.5), bounds.width - tipSize.width - margin)
        var y = anchorRect.minY - tipSize.height - 8
        if y < margin { y = anchorRect.maxY + 8 }
        hoverTooltip.frame = NSRect(x: round(x), y: round(y), width: tipSize.width, height: tipSize.height)
        hoverTooltip.isHidden = false
    }

    private func refreshSnapCandidates(at point: CGPoint) {
        guard autoSnapEnabled else {
            snapCandidates = []
            snapLayerIndex = 0
            return
        }
        let immediate = detector.candidates(at: point)
        snapCandidates = immediate
        snapLayerIndex = min(snapLayerIndex, max(0, immediate.count - 1))
        detector.probeAXAsync(at: point) { [weak self] merged in
            guard let self, self.selectionRect == nil, self.autoSnapEnabled else { return }
            self.snapCandidates = merged
            self.snapLayerIndex = min(self.snapLayerIndex, max(0, merged.count - 1))
            self.needsDisplay = true
        }
    }

    // MARK: - Pointer & Scroll Events

    private var isBrushRedactActive: Bool {
        guard let tool = activeTool else { return false }
        return (tool == .mosaic || tool == .blur) && activeRedactShape == .brush
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverPoint = point
        updateCursor(at: point)

        if selectionRect == nil {
            sampledColor = ScreenCaptureService.sampleColor(
                in: frameSnapshot.image,
                logicalPoint: point,
                viewSize: bounds.size
            )
            refreshSnapCandidates(at: point)
            needsDisplay = true
        } else if isBrushRedactActive {
            needsDisplay = true
        }
    }

    private func updateCursor(at point: CGPoint) {
        if topModeBar.frame.contains(point)
            || (!recordStartBar.isHidden && recordStartBar.frame.contains(point))
            || (!toolbar.isHidden && toolbar.frame.contains(point))
            || (!barcodeBubble.isHidden && barcodeBubble.frame.contains(point)) {
            NSCursor.arrow.set()
            return
        }
        guard let sel = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if let idx = selectedAnnotationIndex, document.items.indices.contains(idx),
           hitAnnotationHandle(at: point, for: document.items[idx]) != nil {
            NSCursor.crosshair.set()
            return
        }
        if let tool = activeTool {
            if sel.contains(point) {
                (tool == .text || tool == .tag ? NSCursor.iBeam : NSCursor.crosshair).set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }
        if let handle = hitHandle(at: point, in: sel) {
            handle.cursor.set()
            return
        }
        if sel.contains(point) {
            if case .movingSelection = mode { NSCursor.closedHand.set() } else { NSCursor.openHand.set() }
            return
        }
        NSCursor.arrow.set()
    }

    override func scrollWheel(with event: NSEvent) {
        guard selectionRect == nil, autoSnapEnabled, snapCandidates.count > 1 else { return }
        if event.scrollingDeltaY > 0 {
            snapLayerIndex = min(snapCandidates.count - 1, snapLayerIndex + 1)
            needsDisplay = true
        } else if event.scrollingDeltaY < 0 {
            snapLayerIndex = max(0, snapLayerIndex - 1)
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        lastDragPoint = point

        if topModeBar.frame.contains(point) { return }
        if !recordStartBar.isHidden && recordStartBar.frame.contains(point) { return }
        if !toolbar.isHidden && toolbar.frame.contains(point) { return }
        if !barcodeBubble.isHidden && barcodeBubble.frame.contains(point) { return }

        if let textField = inlineTextField {
            if !textField.frame.contains(point) { commitInlineTextIfNeeded() }
            return
        }

        guard let sel = selectionRect else {
            mode = .creatingSelection(origin: point)
            hideBarcodeBubble()
            return
        }

        // In screenshot mode, check selected annotation handles & existing editable shapes first.
        if sessionMode == .screenshot {
            if let idx = selectedAnnotationIndex, document.items.indices.contains(idx),
               let dragKind = hitAnnotationHandle(at: point, for: document.items[idx]) {
                mode = .editingAnnotation(index: idx, kind: dragKind, original: document.items[idx], hasPushedUndo: false)
                needsDisplay = true
                return
            }

            if sel.contains(point), let hitIdx = hitExistingAnnotationIndex(at: point) {
                let hitItem = document.items[hitIdx]
                if event.clickCount == 2, (hitItem.tool == .text || hitItem.tool == .tag) {
                    clearSelectedAnnotation()
                    beginInlineText(at: hitItem.start, tool: hitItem.tool, existingIndex: hitIdx)
                    return
                }
                let isPainting = (activeTool?.isFreehand == true) || isBrushRedactActive
                if !isPainting {
                    selectExistingAnnotation(at: hitIdx)
                    mode = .editingAnnotation(index: hitIdx, kind: .move, original: hitItem, hasPushedUndo: false)
                    NSCursor.closedHand.set()
                    needsDisplay = true
                    return
                }
            }

            if selectedAnnotationIndex != nil {
                clearSelectedAnnotation()
                needsDisplay = true
            }
        }

        if event.clickCount == 2, activeTool == nil, sel.contains(point) {
            if sessionMode == .record { startRecordInSelection() } else { exportSelection(saveToDisk: false) }
            return
        }

        if activeTool == nil, let handle = hitHandle(at: point, in: sel) {
            mode = .resizingSelection(handle: handle, original: sel)
            privacyScanTask?.cancel()
            hideBarcodeBubble()
            return
        }

        if sessionMode == .screenshot, let tool = activeTool, sel.contains(point) {
            if tool == .stepBadge {
                let badge = CaptureAnnotation(
                    tool: .stepBadge,
                    start: point,
                    colorHex: activeColorHex,
                    lineWidth: activeSizePreset.strokeWidth,
                    stepNumber: document.nextStepNumber,
                    stepBadgeStyle: activeStepStyle
                )
                document.commit(badge)
                syncToolbarHistory()
                needsDisplay = true
                return
            }
            if tool == .text || tool == .tag {
                beginInlineText(at: point, tool: tool, existingIndex: nil)
                return
            }
            let useBrush = (tool == .mosaic || tool == .blur) && activeRedactShape == .brush
            let draft = CaptureAnnotation(
                tool: tool,
                start: point,
                end: point,
                points: (tool.isFreehand || useBrush) ? [point] : [],
                colorHex: activeColorHex,
                lineWidth: activeSizePreset.strokeWidth,
                redactShape: useBrush ? .brush : .rect
            )
            mode = .drawingAnnotation(draft)
            needsDisplay = true
            return
        }

        if activeTool == nil, sel.contains(point) {
            mode = .movingSelection(offset: CGPoint(x: point.x - sel.minX, y: point.y - sel.minY))
            NSCursor.closedHand.set()
            privacyScanTask?.cancel()
            hideBarcodeBubble()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: point.x - lastDragPoint.x, y: point.y - lastDragPoint.y)
        lastDragPoint = point
        hoverPoint = point

        switch mode {
        case .idle:
            break
        case .creatingSelection(var origin):
            if isSpaceHeld, let sel = selectionRect {
                let movedX = round(min(max(bounds.minX, sel.minX + delta.x), bounds.maxX - sel.width))
                let movedY = round(min(max(bounds.minY, sel.minY + delta.y), bounds.maxY - sel.height))
                origin = CGPoint(x: origin.x + (movedX - sel.minX), y: origin.y + (movedY - sel.minY))
                mode = .creatingSelection(origin: origin)
                selectionRect = CGRect(x: movedX, y: movedY, width: sel.width, height: sel.height)
                needsDisplay = true
                return
            }
            let rect = CGRect(
                x: min(origin.x, point.x),
                y: min(origin.y, point.y),
                width: abs(point.x - origin.x),
                height: abs(point.y - origin.y)
            ).intersection(bounds)
            if rect.width >= 4 || rect.height >= 4 {
                selectionRect = rect
                sampledColor = ScreenCaptureService.sampleColor(
                    in: frameSnapshot.image,
                    logicalPoint: point,
                    viewSize: bounds.size
                )
                toolbar.isHidden = true
                recordStartBar.isHidden = true
                needsDisplay = true
            }
        case .movingSelection(let offset):
            guard let sel = selectionRect else { return }
            let newX = min(max(bounds.minX, point.x - offset.x), bounds.maxX - sel.width)
            let newY = min(max(bounds.minY, point.y - offset.y), bounds.maxY - sel.height)
            selectionRect = CGRect(x: round(newX), y: round(newY), width: sel.width, height: sel.height)
            layoutActiveActionBars()
            needsDisplay = true
        case .resizingSelection(let handle, let original):
            selectionRect = handle.resizedRect(from: original, to: point, within: bounds)
            layoutActiveActionBars()
            needsDisplay = true
        case .drawingAnnotation(var draft):
            let clamped = clampToSelection(point)
            if draft.tool.isFreehand || ((draft.tool == .mosaic || draft.tool == .blur) && draft.redactShape == .brush) {
                draft.points.append(clamped)
            }
            draft.end = clamped
            mode = .drawingAnnotation(draft)
            needsDisplay = true
        case .editingAnnotation(let index, let kind, let original, let hasPushedUndo):
            guard let sel = selectionRect else { return }
            guard hypot(delta.x, delta.y) >= 0.5 else { return }
            // Lazy undo checkpoint: only push once the user actually drags!
            if !hasPushedUndo {
                document.pushCheckpoint()
                mode = .editingAnnotation(index: index, kind: kind, original: original, hasPushedUndo: true)
            }
            let clamped = clampToSelection(point)
            document.update(at: index, recordUndo: false) { item in
                switch kind {
                case .move:
                    item.translate(dx: delta.x, dy: delta.y, clampedWithin: sel)
                case .startPoint:
                    item.start = clamped
                case .endPoint:
                    item.end = clamped
                case .rectCorner(let handle):
                    let resized = handle.resizedRect(from: original.normalizedRect, to: clamped, within: sel)
                    item.start = resized.origin
                    item.end = CGPoint(x: resized.maxX, y: resized.maxY)
                }
            }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        isSpaceHeld = false
        switch mode {
        case .idle:
            break
        case .creatingSelection:
            if selectionRect == nil, autoSnapEnabled, let snapped = currentSnapCandidate {
                selectionRect = snapped.rect
            }
            mode = .idle
            applySelectionAndModeUI()
            updateCursor(at: point)
            needsDisplay = true
        case .movingSelection, .resizingSelection:
            mode = .idle
            layoutActiveActionBars()
            if sessionMode == .screenshot { scheduleInlineBarcodeScan() }
            updateCursor(at: point)
            needsDisplay = true
        case .drawingAnnotation(let draft):
            mode = .idle
            let isBrush = draft.tool.isFreehand || ((draft.tool == .mosaic || draft.tool == .blur) && draft.redactShape == .brush)
            let valid = isBrush ? !draft.points.isEmpty : (draft.normalizedRect.width >= 3 || draft.normalizedRect.height >= 3)
            if valid {
                document.commit(draft)
                if draft.isEditableShape {
                    selectExistingAnnotation(at: document.items.count - 1)
                }
                syncToolbarHistory()
            }
            needsDisplay = true
        case .editingAnnotation(_, _, _, let hasPushedUndo):
            mode = .idle
            if hasPushedUndo { syncToolbarHistory() }
            updateCursor(at: point)
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if selectionRect != nil {
            commitInlineTextIfNeeded()
            privacyScanTask?.cancel()
            hideBarcodeBubble()
            updateHoverTooltip(info: nil, anchorView: nil)
            mode = .idle
            isSpaceHeld = false
            selectionRect = nil
            clearSelectedAnnotation()
            activeTool = nil
            toolbar.selectedTool = nil
            toolbar.isHidden = true
            recordStartBar.isHidden = true
            // Hard reset so ⌘Z never resurrects discarded annotations from an earlier selection.
            document.reset()
            syncToolbarHistory()
            updateCursor(at: convert(event.locationInWindow, from: nil))
            needsDisplay = true
        } else {
            onCancelRequested?()
        }
    }

    // MARK: - Keyboard Shortcuts

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { isSpaceHeld = false }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 49 {
            isSpaceHeld = true
            return
        }
        if event.keyCode == 53 { // Esc
            if inlineTextField != nil {
                cancelInlineText()
            } else if selectedAnnotationIndex != nil {
                clearSelectedAnnotation()
                needsDisplay = true
            } else {
                onCancelRequested?()
            }
            return
        }
        if (event.keyCode == 51 || event.keyCode == 117), inlineTextField == nil,
           let idx = selectedAnnotationIndex {
            document.remove(at: idx)
            clearSelectedAnnotation()
            syncToolbarHistory()
            needsDisplay = true
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if selectionRect != nil {
                if sessionMode == .record { startRecordInSelection() } else { exportSelection(saveToDisk: false) }
            }
            return
        }
        if flags.contains(.command), key == "z" {
            if flags.contains(.shift) { performRedo() } else { performUndo() }
            return
        }
        if flags.contains(.command), key == "s", sessionMode == .screenshot, selectionRect != nil {
            exportSelection(saveToDisk: true)
            return
        }
        if flags.contains(.command), key == "c", sessionMode == .screenshot, selectionRect != nil {
            exportSelection(saveToDisk: false)
            return
        }
        if flags.contains(.command), key == "a" {
            selectionRect = bounds
            applySelectionAndModeUI()
            return
        }

        // Arrow-key micro-nudge (1pt or 10pt with Shift)
        if let sel = selectionRect, inlineTextField == nil,
           [123, 124, 125, 126].contains(Int(event.keyCode)) {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            var dx: CGFloat = 0, dy: CGFloat = 0
            switch event.keyCode {
            case 123: dx = -step
            case 124: dx = step
            case 125: dy = step
            case 126: dy = -step
            default: break
            }
            let newX = min(max(bounds.minX, sel.minX + dx), bounds.maxX - sel.width)
            let newY = min(max(bounds.minY, sel.minY + dy), bounds.maxY - sel.height)
            selectionRect = CGRect(x: round(newX), y: round(newY), width: sel.width, height: sel.height)
            layoutActiveActionBars()
            needsDisplay = true
            return
        }

        // Global mode hotkeys (S / L / V) work both before AND after locking selection!
        if inlineTextField == nil && flags.intersection([.command, .control]).isEmpty {
            if key == "s" { setSessionMode(.screenshot); return }
            if key == "l" { setSessionMode(.longShot); return }
            if key == "v" { setSessionMode(.record); return }
        }

        // Screenshot-only hotkeys when selection is locked in screenshot mode
        if selectionRect != nil, sessionMode == .screenshot,
           inlineTextField == nil, flags.intersection([.command, .control]).isEmpty {
            if let digit = Int(key), (1...8).contains(digit) {
                toolbar.selectPrimarySlotIndex(digit - 1)
                return
            }
            if key == "p" { exportForPin(); return }
            if key == "t" { exportForOCR(); return }
            if key == "y" {
                exportForTranslation(mode: flags.contains(.option) ? .translateSideBySide : .translateInPlace)
                return
            }
            if key == "m" { performOneClickPrivacyRedaction(); return }
        }

        if selectionRect == nil {
            if key == "c", let color = sampledColor {
                let text = flags.contains(.shift) ? color.rgbString : color.hexString
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                onColorCopied?(text)
                onCancelRequested?()
                return
            }
            if key == "u" {
                autoSnapEnabled.toggle()
                refreshSnapCandidates(at: hoverPoint)
                needsDisplay = true
                return
            }
            if key == "[" && snapCandidates.count > 1 {
                snapLayerIndex = max(0, snapLayerIndex - 1)
                needsDisplay = true
                return
            }
            if key == "]" && snapCandidates.count > 1 {
                snapLayerIndex = min(snapCandidates.count - 1, snapLayerIndex + 1)
                needsDisplay = true
                return
            }
        }
    }

    // MARK: - Editable Annotation Selection

    private func selectExistingAnnotation(at index: Int) {
        guard document.items.indices.contains(index) else { return }
        let item = document.items[index]
        selectedAnnotationIndex = index
        activeColorHex = item.colorHex
        activeSizePreset = item.sizePreset
        toolbar.selectedColorHex = item.colorHex
        toolbar.selectedSizePreset = item.sizePreset
        if item.tool == .stepBadge {
            activeStepStyle = item.stepBadgeStyle
            toolbar.selectedStepStyle = item.stepBadgeStyle
        }
        if item.tool == .text {
            activeTextStyle = item.textStyle
            toolbar.selectedTextStyle = item.textStyle
        }
        // Opens contextual sub-bar for the selected annotation even when activeTool == nil!
        toolbar.inspectedTool = item.tool
    }

    private func clearSelectedAnnotation() {
        selectedAnnotationIndex = nil
        toolbar.inspectedTool = nil
    }

    private func hitExistingAnnotationIndex(at point: CGPoint) -> Int? {
        for idx in stride(from: document.items.count - 1, through: 0, by: -1) {
            let item = document.items[idx]
            if item.isEditableShape && item.hitTest(point: point) { return idx }
        }
        return nil
    }

    private func hitAnnotationHandle(at point: CGPoint, for item: CaptureAnnotation) -> AnnotationDragKind? {
        switch item.tool {
        case .arrow, .line:
            if hypot(point.x - item.start.x, point.y - item.start.y) <= 9 { return .startPoint }
            if hypot(point.x - item.end.x, point.y - item.end.y) <= 9 { return .endPoint }
            return nil
        case .rectangle, .ellipse:
            let r = item.normalizedRect
            for corner in [CaptureSelectionHandle.topLeft, .topRight, .bottomRight, .bottomLeft] {
                let c = corner.center(in: r)
                if hypot(point.x - c.x, point.y - c.y) <= 9 { return .rectCorner(corner) }
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Inline QR / Barcode Scan

    private func hideBarcodeBubble() {
        barcodeScanTask?.cancel()
        barcodeScanTask = nil
        barcodeBubble.isHidden = true
    }

    private func scheduleInlineBarcodeScan() {
        hideBarcodeBubble()
        guard sessionMode == .screenshot,
              let sel = selectionRect,
              sel.width >= 36, sel.height >= 36,
              let cropped = ScreenCaptureService.crop(
                image: frameSnapshot.image,
                logicalRect: sel,
                viewSize: bounds.size
              ) else { return }

        barcodeScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let hits = await CaptureVisionService.detectBarcodes(in: cropped)
            guard !Task.isCancelled, let self, self.sessionMode == .screenshot,
                  self.selectionRect == sel, !hits.isEmpty else { return }
            if let size = self.barcodeBubble.configure(hits: hits) {
                self.barcodeBubble.frame.size = size
                self.barcodeBubble.isHidden = false
                self.layoutBarcodeBubble()
            }
        }
    }

    private func layoutBarcodeBubble() {
        guard !barcodeBubble.isHidden, let sel = selectionRect else { return }
        let size = barcodeBubble.frame.size
        let margin: CGFloat = 8
        let x = min(max(margin, sel.minX), bounds.width - size.width - margin)
        let toolbarBelow = toolbar.frame.minY >= sel.maxY
        var y: CGFloat
        if toolbarBelow {
            y = sel.minY - size.height - 34
            if y < margin { y = sel.minY + 34 }
        } else {
            y = sel.maxY + 8
            if y + size.height > bounds.height - margin { y = sel.maxY - size.height - 8 }
        }
        barcodeBubble.frame = NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    // MARK: - WYSIWYG Transparent Inline Text & Tag Editor

    private func beginInlineText(at point: CGPoint, tool: CaptureTool, existingIndex: Int?) {
        commitInlineTextIfNeeded()
        inlineTextOrigin = point
        inlineEditingTool = tool
        inlineEditingExistingIndex = existingIndex

        var initialText = ""
        if let idx = existingIndex, document.items.indices.contains(idx) {
            let existing = document.items[idx]
            initialText = existing.text
            activeColorHex = existing.colorHex
            activeSizePreset = existing.sizePreset
            activeTextStyle = existing.textStyle
            toolbar.selectedColorHex = existing.colorHex
            toolbar.selectedSizePreset = existing.sizePreset
            toolbar.selectedTextStyle = existing.textStyle
        }

        let fontSize = (tool == .tag) ? max(12, activeSizePreset.fontSize * 0.72) : activeSizePreset.fontSize
        let fieldW: CGFloat = (tool == .tag) ? 180 : 240
        let fieldH: CGFloat = ceil(fontSize * 1.45) + 8
        let clampedX = min(max(bounds.minX + 6, point.x + (tool == .tag ? 8 : 0)), bounds.maxX - fieldW - 6)
        let clampedY = min(max(bounds.minY + 6, point.y - (tool == .tag ? fieldH * 0.5 : 4)), bounds.maxY - fieldH - 6)

        let tf = NSTextField(frame: NSRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
        tf.stringValue = initialText
        tf.isBordered = false
        tf.drawsBackground = true
        tf.focusRingType = .none
        tf.placeholderString = (tool == .tag) ? "输入标签，回车确认" : "输入文字，回车确认"
        tf.delegate = self
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 6
        tf.layer?.borderWidth = 1.2
        tf.layer?.borderColor = CaptureHUDStyle.accent.withAlphaComponent(0.85).cgColor
        addSubview(tf)
        inlineTextField = tf
        refreshInlineTextAppearance()
        window?.makeFirstResponder(tf)
        needsDisplay = true
    }

    private func refreshInlineTextAppearance() {
        guard let tf = inlineTextField else { return }
        let fontSize = (inlineEditingTool == .tag) ? max(12, activeSizePreset.fontSize * 0.72) : activeSizePreset.fontSize
        let swatch = CaptureColorSwatch(hex: activeColorHex, name: "")
        tf.font = .systemFont(ofSize: fontSize, weight: .semibold)
        tf.frame.size.height = ceil(fontSize * 1.45) + 8

        if inlineEditingTool == .tag || activeTextStyle == .capsule {
            tf.backgroundColor = swatch.nsColor
            tf.textColor = swatch.contrastingInkNSColor
        } else {
            tf.backgroundColor = NSColor.clear
            tf.textColor = swatch.nsColor
        }
    }

    private func commitInlineTextIfNeeded() {
        guard let tf = inlineTextField else { return }
        let text = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let editIdx = inlineEditingExistingIndex
        let tool = inlineEditingTool
        tf.removeFromSuperview()
        inlineTextField = nil
        inlineEditingExistingIndex = nil
        window?.makeFirstResponder(self)

        if let idx = editIdx, document.items.indices.contains(idx) {
            if text.isEmpty {
                document.remove(at: idx)
            } else {
                document.update(at: idx) { item in
                    item.text = text
                    item.colorHex = activeColorHex
                    item.lineWidth = activeSizePreset.strokeWidth
                    item.textStyle = activeTextStyle
                }
            }
            syncToolbarHistory()
            needsDisplay = true
        } else if !text.isEmpty {
            let annotation = CaptureAnnotation(
                tool: tool,
                start: inlineTextOrigin,
                colorHex: activeColorHex,
                lineWidth: activeSizePreset.strokeWidth,
                text: text,
                textStyle: activeTextStyle
            )
            document.commit(annotation)
            syncToolbarHistory()
            needsDisplay = true
        }
    }

    private func cancelInlineText() {
        inlineTextField?.removeFromSuperview()
        inlineTextField = nil
        inlineEditingExistingIndex = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { commitInlineTextIfNeeded(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelInlineText(); return true }
        return false
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let activeRect = selectionRect ?? (autoSnapEnabled ? currentSnapCandidate?.rect : nil)

        // 1. Dim scrim outside active selection.
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if let activeRect {
            let scrimPath = CGMutablePath()
            scrimPath.addRect(bounds)
            scrimPath.addRect(activeRect)
            ctx.addPath(scrimPath)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 2. Committed + draft annotations clipped to selection.
        if let sel = selectionRect {
            ctx.saveGState()
            ctx.clip(to: sel)
            var toDraw: [CaptureAnnotation] = []
            for (idx, item) in document.items.enumerated() where idx != inlineEditingExistingIndex {
                toDraw.append(item)
            }
            if case .drawingAnnotation(let draft) = mode { toDraw.append(draft) }
            CaptureAnnotationRenderer.drawAnnotations(
                toDraw,
                in: ctx,
                backingImage: frameSnapshot.image,
                viewSize: bounds.size,
                redactionCache: redactionCache
            )

            if let selIdx = selectedAnnotationIndex, document.items.indices.contains(selIdx) {
                drawAnnotationSelectionHandles(for: document.items[selIdx], in: ctx)
            }

            if isBrushRedactActive, sel.contains(hoverPoint),
               !toolbar.frame.contains(hoverPoint), !topModeBar.frame.contains(hoverPoint) {
                let r = activeSizePreset.brushDiameter * 0.5
                let ring = CGRect(x: hoverPoint.x - r, y: hoverPoint.y - r, width: r * 2, height: r * 2)
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(2.4)
                ctx.strokeEllipse(in: ring)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: ring)
            }
            ctx.restoreGState()
        }

        // 3. Selection border, handles, and dimension + snap badge.
        if let activeRect {
            ctx.saveGState()
            ctx.setStrokeColor(CaptureHUDStyle.accentColor.cgColor)
            ctx.setLineWidth(selectionRect != nil ? 1.5 : 2.0)
            ctx.stroke(activeRect)
            ctx.restoreGState()

            if let sel = selectionRect, activeTool == nil { drawHandles(for: sel, in: ctx) }
            drawDimensionAndSnapBadge(for: activeRect, in: ctx)
        }

        // 4. Edge-padded magnifier loupe while picking initial region.
        if selectionRect == nil || isCreatingSelection {
            drawMagnifier(near: hoverPoint, in: ctx)
        }
    }

    private func drawAnnotationSelectionHandles(for item: CaptureAnnotation, in ctx: CGContext) {
        let dotR: CGFloat = 4.5
        func drawDot(at pt: CGPoint) {
            let r = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(CaptureHUDStyle.accent.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: r)
        }

        switch item.tool {
        case .arrow, .line:
            drawDot(at: item.start)
            drawDot(at: item.end)
        case .rectangle, .ellipse:
            let r = item.normalizedRect
            ctx.saveGState()
            ctx.setStrokeColor(CaptureHUDStyle.accent.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(r.insetBy(dx: -3, dy: -3))
            ctx.restoreGState()
            for corner in [CaptureSelectionHandle.topLeft, .topRight, .bottomRight, .bottomLeft] {
                drawDot(at: corner.center(in: r))
            }
        case .stepBadge, .text, .tag:
            let b = item.interactiveBounds.insetBy(dx: -2, dy: -2)
            ctx.saveGState()
            ctx.setStrokeColor(CaptureHUDStyle.accent.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(b)
            ctx.restoreGState()
        default:
            break
        }
    }

    private var isCreatingSelection: Bool {
        if case .creatingSelection = mode { return true }
        return false
    }

    private var currentSnapCandidate: CaptureSnapCandidate? {
        guard snapCandidates.indices.contains(snapLayerIndex) else { return nil }
        return snapCandidates[snapLayerIndex]
    }

    private func drawHandles(for rect: CGRect, in ctx: CGContext) {
        let r: CGFloat = 4.0
        for handle in CaptureSelectionHandle.allCases {
            let c = handle.center(in: rect)
            let dot = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(CaptureHUDStyle.accent.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: dot)
        }
    }

    private func drawDimensionAndSnapBadge(for rect: CGRect, in ctx: CGContext) {
        let scale = frameSnapshot.scaleFactor
        let pw = Int(round(rect.width * scale))
        let ph = Int(round(rect.height * scale))

        var text = "\(pw) × \(ph)"
        if selectionRect == nil, autoSnapEnabled, let candidate = currentSnapCandidate {
            let layerSuffix = snapCandidates.count > 1 ? " · \(snapLayerIndex + 1)/\(snapCandidates.count) 滚轮切层" : ""
            text = "\(candidate.label) · \(text)\(layerSuffix)"
        }

        let nsText = text as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: CaptureHUDStyle.primaryInk
        ]
        let size = nsText.size(withAttributes: attrs)
        let badgeW = size.width + 16
        let badgeH: CGFloat = 22
        let y = rect.minY >= badgeH + 6 ? (rect.minY - badgeH - 6) : (rect.minY + 6)
        let x = min(max(6, rect.minX), bounds.width - badgeW - 6)
        let badgeRect = CGRect(x: x, y: y, width: badgeW, height: badgeH)

        ctx.setFillColor(CaptureHUDStyle.surfaceColor.cgColor)
        ctx.addPath(CGPath(roundedRect: badgeRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(CaptureHUDStyle.borderColor.cgColor)
        ctx.setLineWidth(0.8)
        ctx.addPath(CGPath(roundedRect: badgeRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.strokePath()
        nsText.draw(at: CGPoint(x: badgeRect.minX + 8, y: badgeRect.minY + (badgeH - size.height) * 0.5), withAttributes: attrs)
    }

    private func drawMagnifier(near point: CGPoint, in ctx: CGContext) {
        let loupeW: CGFloat = 136
        let loupeH: CGFloat = 130
        let offset: CGFloat = 20
        var lx = point.x + offset
        var ly = point.y + offset
        if lx + loupeW > bounds.maxX - 8 { lx = point.x - loupeW - offset }
        if ly + loupeH > bounds.maxY - 8 { ly = point.y - loupeH - offset }
        let loupeRect = CGRect(x: round(lx), y: round(ly), width: loupeW, height: loupeH)

        ctx.saveGState()
        let bgPath = CGPath(roundedRect: loupeRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setFillColor(CaptureHUDStyle.elevatedSurfaceColor.cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        // Edge-padded preview so pixels near screen borders never stretch or misalign crosshair.
        let previewRect = CGRect(x: loupeRect.minX + 4, y: loupeRect.minY + 4, width: loupeW - 8, height: 80)
        let sampleW: CGFloat = 16
        let sampleH: CGFloat = 10
        let desired = CGRect(x: point.x - sampleW * 0.5, y: point.y - sampleH * 0.5, width: sampleW, height: sampleH)
        let clipped = desired.intersection(bounds)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: previewRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(previewRect)

        if !clipped.isNull, let zoomed = ScreenCaptureService.crop(
            image: frameSnapshot.image,
            logicalRect: clipped,
            viewSize: bounds.size
        ) {
            let scaleX = previewRect.width / sampleW
            let scaleY = previewRect.height / sampleH
            let dst = CGRect(
                x: previewRect.minX + (clipped.minX - desired.minX) * scaleX,
                y: previewRect.minY + (clipped.minY - desired.minY) * scaleY,
                width: clipped.width * scaleX,
                height: clipped.height * scaleY
            )
            ctx.interpolationQuality = .none
            ctx.translateBy(x: dst.minX, y: dst.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(zoomed, in: CGRect(origin: .zero, size: dst.size))
        }
        ctx.restoreGState()

        ctx.setStrokeColor(CaptureHUDStyle.accent.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: previewRect.midX, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: previewRect.midX, y: previewRect.maxY))
        ctx.move(to: CGPoint(x: previewRect.minX, y: previewRect.midY))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: previewRect.midY))
        ctx.strokePath()

        let hexText = (sampledColor?.hexString ?? "#------") as NSString
        let swatchRect = CGRect(x: loupeRect.minX + 8, y: previewRect.maxY + 8, width: 12, height: 12)
        ctx.setFillColor((sampledColor?.nsColor ?? .gray).cgColor)
        ctx.addPath(CGPath(roundedRect: swatchRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()

        hexText.draw(
            at: CGPoint(x: swatchRect.maxX + 6, y: previewRect.maxY + 7),
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: CaptureHUDStyle.primaryInk]
        )

        let hint = (isCreatingSelection ? "按住 Space 平移选区" : "C 取色 · U 吸附 · ⌘A 全屏") as NSString
        hint.draw(
            at: CGPoint(x: loupeRect.minX + 8, y: previewRect.maxY + 25),
            withAttributes: [.font: NSFont.systemFont(ofSize: 9.0, weight: .regular), .foregroundColor: CaptureHUDStyle.secondaryInk]
        )

        ctx.setStrokeColor(CaptureHUDStyle.borderColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(bgPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Helpers & Export

    private func hitHandle(at point: CGPoint, in rect: CGRect) -> CaptureSelectionHandle? {
        for handle in CaptureSelectionHandle.allCases {
            let c = handle.center(in: rect)
            if hypot(point.x - c.x, point.y - c.y) <= 8.0 { return handle }
        }
        return nil
    }

    private func clampToSelection(_ point: CGPoint) -> CGPoint {
        guard let sel = selectionRect else { return point }
        return CGPoint(x: min(max(sel.minX, point.x), sel.maxX), y: min(max(sel.minY, point.y), sel.maxY))
    }

    private func performUndo() {
        clearSelectedAnnotation()
        if document.undo() { syncToolbarHistory(); needsDisplay = true }
    }

    private func performRedo() {
        clearSelectedAnnotation()
        if document.redo() { syncToolbarHistory(); needsDisplay = true }
    }

    private func syncToolbarHistory() {
        toolbar.canUndo = document.canUndo
        toolbar.canRedo = document.canRedo
    }

    private func appKitSelectionRect() -> NSRect? {
        guard let sel = selectionRect else { return nil }
        let screenFrame = frameSnapshot.logicalFrame
        return NSRect(
            x: screenFrame.minX + sel.minX,
            y: screenFrame.maxY - sel.maxY,
            width: sel.width,
            height: sel.height
        )
    }

    private func compositeSelectionImage() -> CGImage? {
        commitInlineTextIfNeeded()
        guard let sel = selectionRect else { return nil }
        return CaptureAnnotationRenderer.renderComposite(
            baseImage: frameSnapshot.image,
            selectionRect: sel,
            viewSize: bounds.size,
            annotations: document.items,
            redactionCache: redactionCache
        )
    }

    private func exportSelection(saveToDisk: Bool) {
        guard let image = compositeSelectionImage() else { onCancelRequested?(); return }
        if saveToDisk {
            onSaveRequested?(image, frameSnapshot.scaleFactor)
        } else {
            onCopyRequested?(image, frameSnapshot.scaleFactor)
        }
    }

    private func exportForPin() {
        guard let image = compositeSelectionImage(), let rect = appKitSelectionRect() else { return }
        onPinRequested?(image, frameSnapshot.scaleFactor, rect)
    }

    private func exportForOCR() {
        guard let image = compositeSelectionImage(), let rect = appKitSelectionRect() else { return }
        onOCRRequested?(image, frameSnapshot.scaleFactor, rect)
    }

    private func exportForTranslation(mode: CaptureResultInitialMode) {
        guard let image = compositeSelectionImage() else { return }
        onTranslateRequested?(image, frameSnapshot.scaleFactor, mode)
    }

    private func startLongShotInSelection() {
        guard let rect = appKitSelectionRect() else { return }
        onLongShotRequested?(frameSnapshot.screen, rect)
    }

    private func startRecordInSelection() {
        guard let rect = appKitSelectionRect() else { return }
        onRecordRequested?(
            frameSnapshot.screen,
            rect,
            recordStartBar.recordingFormat,
            recordStartBar.captureSystemAudio
        )
    }

    private func performOneClickPrivacyRedaction() {
        privacyScanTask?.cancel()
        guard let capturedSel = selectionRect,
              let cropped = ScreenCaptureService.crop(
                image: frameSnapshot.image,
                logicalRect: capturedSel,
                viewSize: bounds.size
              ) else { return }

        privacyScanTask = Task { @MainActor [weak self] in
            let normalizedRects = await CaptureVisionService.detectSensitiveNormalizedRects(in: cropped)
            guard !Task.isCancelled, let self,
                  self.sessionMode == .screenshot,
                  self.selectionRect == capturedSel else { return }
            guard !normalizedRects.isEmpty else {
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(text: "未检测到敏感信息（密钥/邮箱/手机号/身份证/IP）", icon: "eye.slash", tint: BenchTheme.secondary)
                )
                return
            }
            let mosaics = normalizedRects.map { nr -> CaptureAnnotation in
                let r = CGRect(
                    x: capturedSel.minX + nr.minX * capturedSel.width,
                    y: capturedSel.minY + nr.minY * capturedSel.height,
                    width: nr.width * capturedSel.width,
                    height: nr.height * capturedSel.height
                )
                return CaptureAnnotation(
                    tool: .mosaic,
                    start: r.origin,
                    end: CGPoint(x: r.maxX, y: r.maxY),
                    lineWidth: CaptureSizePreset.medium.strokeWidth,
                    redactShape: .rect
                )
            }
            self.document.commitBatch(mosaics)
            self.syncToolbarHistory()
            self.needsDisplay = true
        }
    }
}
