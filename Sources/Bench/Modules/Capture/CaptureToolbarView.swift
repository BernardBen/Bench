import AppKit
import Foundation

// MARK: - Primary tool group mapping (1–8)

private enum CapturePrimarySlot: Int, CaseIterable {
    case shape = 0
    case ellipse
    case arrow
    case draw
    case stepBadge
    case text
    case tag
    case redact

    var defaultTool: CaptureTool {
        switch self {
        case .shape: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .draw: return .pen
        case .stepBadge: return .stepBadge
        case .text: return .text
        case .tag: return .tag
        case .redact: return .mosaic
        }
    }

    var variants: [CaptureTool] {
        switch self {
        case .shape: return [.rectangle, .line, .spotlight]
        case .ellipse: return [.ellipse]
        case .arrow: return [.arrow]
        case .draw: return [.pen, .highlighter]
        case .stepBadge: return [.stepBadge]
        case .text: return [.text]
        case .tag: return [.tag]
        case .redact: return [.mosaic, .blur]
        }
    }

    var tooltip: CaptureTooltipInfo {
        switch self {
        case .shape: return CaptureTooltipInfo(title: "矩形 / 直线 / 聚光灯", shortcut: "1", detail: "框选重点、画直线或开启聚光灯压暗背景聚焦")
        case .ellipse: return CaptureTooltipInfo(title: "椭圆 / 圆圈", shortcut: "2", detail: "圈出按钮或关键数值")
        case .arrow: return CaptureTooltipInfo(title: "箭头", shortcut: "3", detail: "箭头与线宽联动，画完可拖动端点")
        case .draw: return CaptureTooltipInfo(title: "画笔 / 荧光笔", shortcut: "4", detail: "自由批注，次栏切荧光笔")
        case .stepBadge: return CaptureTooltipInfo(title: "步骤序号", shortcut: "5", detail: "圆点/水滴双样式，自动递增 1、2、3…")
        case .text: return CaptureTooltipInfo(title: "文字标注", shortcut: "6", detail: "无底色/胶囊/描边三样式，双击可重编")
        case .tag: return CaptureTooltipInfo(title: "标签说明", shortcut: "7", detail: "飞书式指向胶囊标签，可拖动与重编")
        case .redact: return CaptureTooltipInfo(title: "马赛克 / 模糊", shortcut: "8", detail: "支持画笔涂抹/框选与 3 档画笔尺寸")
        }
    }

    static func slot(for tool: CaptureTool) -> CapturePrimarySlot {
        switch tool {
        case .rectangle, .line, .spotlight: return .shape
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pen, .highlighter: return .draw
        case .stepBadge: return .stepBadge
        case .text: return .text
        case .tag: return .tag
        case .mosaic, .blur: return .redact
        }
    }
}

private extension CaptureTool {
    var vectorIconKind: CaptureIconKind {
        switch self {
        case .rectangle: return .rectangle
        case .line: return .line
        case .spotlight: return .spotlight
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pen: return .pen
        case .highlighter: return .highlighter
        case .stepBadge: return .stepBadge
        case .text: return .text
        case .tag: return .tag
        case .mosaic: return .mosaic
        case .blur: return .blur
        }
    }
}

// MARK: - 2-Tier Compact Bench Floating Toolbar

@MainActor
final class CaptureToolbarView: NSView {
    override var isFlipped: Bool { true }

    /// Active drawing tool (arms new shape creation).
    var selectedTool: CaptureTool? {
        didSet {
            if let tool = selectedTool {
                rememberedVariant[CapturePrimarySlot.slot(for: tool)] = tool
            }
            updateSubBarAndHighlights(slotIconsChanged: oldValue != selectedTool)
        }
    }

    /// Tool of a selected existing annotation (opens sub-bar for restyling without arming draw mode).
    var inspectedTool: CaptureTool? {
        didSet {
            guard oldValue != inspectedTool else { return }
            updateSubBarAndHighlights(slotIconsChanged: false)
        }
    }

    var selectedColorHex: UInt32 = CaptureColorSwatch.presets[0].hex { didSet { refreshSubBarHighlights() } }
    var selectedSizePreset: CaptureSizePreset = .medium { didSet { refreshSubBarHighlights() } }
    var selectedStepStyle: CaptureStepBadgeStyle = .circle { didSet { refreshSubBarHighlights() } }
    var selectedTextStyle: CaptureTextStyle = .plain { didSet { refreshSubBarHighlights() } }
    var selectedRedactShape: CaptureRedactShape = .brush { didSet { refreshSubBarHighlights() } }

    var canUndo = false {
        didSet {
            undoButton.isEnabled = canUndo
            undoButton.alphaValue = canUndo ? 1.0 : 0.42
        }
    }
    var canRedo = false {
        didSet {
            redoButton.isEnabled = canRedo
            redoButton.alphaValue = canRedo ? 1.0 : 0.42
        }
    }

    var onSelectTool: ((CaptureTool?) -> Void)?
    var onSelectColor: ((UInt32) -> Void)?
    var onSelectSizePreset: ((CaptureSizePreset) -> Void)?
    var onSelectStepStyle: ((CaptureStepBadgeStyle) -> Void)?
    var onSelectTextStyle: ((CaptureTextStyle) -> Void)?
    var onSelectRedactShape: ((CaptureRedactShape) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onRedactPrivacy: (() -> Void)?
    var onOCR: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onPin: (() -> Void)?
    var onSave: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSizePreferenceChanged: (() -> Void)?
    var onHoverTooltip: ((CaptureTooltipInfo?, NSView?) -> Void)?

    static let primarySize = NSSize(width: 578, height: 40)
    static let subBarHeight: CGFloat = 34
    static let tierGap: CGFloat = 6

    private var activeSubBarTool: CaptureTool? { selectedTool ?? inspectedTool }

    var preferredSize: NSSize {
        if activeSubBarTool != nil {
            return NSSize(width: Self.primarySize.width, height: Self.primarySize.height + Self.tierGap + Self.subBarHeight)
        }
        return Self.primarySize
    }

    private let primaryPanel = NSVisualEffectView()
    private let subPanel = NSVisualEffectView()
    private let subStack = NSStackView()

    private var slotButtons: [CapturePrimarySlot: CaptureHoverButton] = [:]
    private var slotDisplayedIcon: [CapturePrimarySlot: (CaptureIconKind, Bool)] = [:]
    private var rememberedVariant: [CapturePrimarySlot: CaptureTool] = [:]
    private var variantButtons: [CaptureTool: CaptureHoverButton] = [:]
    private var stepStyleButtons: [CaptureStepBadgeStyle: CaptureHoverButton] = [:]
    private var textStyleButtons: [CaptureTextStyle: CaptureHoverButton] = [:]
    private var redactShapeButtons: [CaptureRedactShape: CaptureHoverButton] = [:]
    private var colorButtons: [UInt32: CaptureHoverButton] = [:]
    private var sizeButtons: [CaptureSizePreset: CaptureHoverButton] = [:]
    private struct SubBarSignature: Equatable {
        let tool: CaptureTool
        let showsVariants: Bool
    }

    private let undoButton = CaptureHoverButton()
    private let redoButton = CaptureHoverButton()
    private var lastBuiltSubBarSignature: SubBarSignature?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        CaptureHUDStyle.applyShadow(to: self)
        buildPrimaryBar()
        buildSubBarShell()
        refreshSlotButtons(forceIcons: true)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        primaryPanel.frame = NSRect(x: 0, y: 0, width: Self.primarySize.width, height: Self.primarySize.height)
        if activeSubBarTool != nil {
            subPanel.isHidden = false
            let subWidth = min(Self.primarySize.width, max(220, subStack.fittingSize.width + 20))
            subPanel.frame = NSRect(
                x: 0,
                y: Self.primarySize.height + Self.tierGap,
                width: subWidth,
                height: Self.subBarHeight
            )
        } else {
            subPanel.isHidden = true
        }
    }

    func selectPrimarySlotIndex(_ index: Int) {
        guard let slot = CapturePrimarySlot(rawValue: index) else { return }
        let target = rememberedVariant[slot] ?? slot.defaultTool
        if let current = selectedTool, CapturePrimarySlot.slot(for: current) == slot {
            selectedTool = nil
        } else {
            selectedTool = target
        }
        onSelectTool?(selectedTool)
    }

    private func updateSubBarAndHighlights(slotIconsChanged: Bool) {
        let signature = activeSubBarTool.map { SubBarSignature(tool: $0, showsVariants: selectedTool != nil) }
        if lastBuiltSubBarSignature != signature {
            rebuildSubBar()
            lastBuiltSubBarSignature = signature
            onSizePreferenceChanged?()
        }
        refreshSlotButtons(forceIcons: slotIconsChanged)
        refreshSubBarHighlights()
    }

    private func buildPrimaryBar() {
        CaptureHUDStyle.apply(to: primaryPanel, radius: 12)
        addSubview(primaryPanel)

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        primaryPanel.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: primaryPanel.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: primaryPanel.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: primaryPanel.centerYAnchor)
        ])

        for slot in CapturePrimarySlot.allCases {
            let btn = makeIconButton(icon: slot.defaultTool.vectorIconKind, tooltip: slot.tooltip) { [weak self] in
                self?.selectPrimarySlotIndex(slot.rawValue)
            }
            slotButtons[slot] = btn
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(CaptureHUDStyle.makeSeparator())

        stack.addArrangedSubview(makeIconButton(
            icon: .privacy,
            tooltip: CaptureTooltipInfo(title: "一键隐私打码", shortcut: "M", detail: "自动识别密钥/手机号/邮箱并打码")
        ) { [weak self] in self?.onRedactPrivacy?() })

        stack.addArrangedSubview(makeIconButton(
            icon: .ocr,
            tooltip: CaptureTooltipInfo(title: "离线识字", shortcut: "T", detail: "选区旁轻量浮窗识字，支持编辑后复制")
        ) { [weak self] in self?.onOCR?() })

        stack.addArrangedSubview(makeIconButton(
            icon: .translate,
            tooltip: CaptureTooltipInfo(title: "离线翻译", shortcut: "Y", detail: "原位译图覆盖 / 双语对照（⌥Y对照）")
        ) { [weak self] in self?.onTranslate?() })

        stack.addArrangedSubview(makeIconButton(
            icon: .pin,
            tooltip: CaptureTooltipInfo(title: "桌面贴图", shortcut: "P", detail: "置顶悬浮、滚轮缩放、穿透")
        ) { [weak self] in self?.onPin?() })

        stack.addArrangedSubview(CaptureHUDStyle.makeSeparator())

        configureIconButton(
            undoButton,
            icon: .undo,
            tooltip: CaptureTooltipInfo(title: "撤销", shortcut: "⌘Z", detail: "撤回上一步标注")
        ) { [weak self] in self?.onUndo?() }
        configureIconButton(
            redoButton,
            icon: .redo,
            tooltip: CaptureTooltipInfo(title: "重做", shortcut: "⌘⇧Z", detail: "恢复已撤回标注")
        ) { [weak self] in self?.onRedo?() }
        undoButton.isEnabled = false
        redoButton.isEnabled = false
        undoButton.alphaValue = 0.42
        redoButton.alphaValue = 0.42
        stack.addArrangedSubview(undoButton)
        stack.addArrangedSubview(redoButton)

        stack.addArrangedSubview(makeIconButton(
            icon: .save,
            tooltip: CaptureTooltipInfo(title: "保存 PNG", shortcut: "⌘S", detail: "保存到默认截图文件夹")
        ) { [weak self] in self?.onSave?() })

        let cancelBtn = makeIconButton(
            icon: .cancel,
            tint: CaptureHUDStyle.dangerInk,
            hoverFill: CaptureHUDStyle.dangerHoverFill,
            tooltip: CaptureTooltipInfo(title: "取消", shortcut: "Esc", detail: "退出本次截屏")
        ) { [weak self] in self?.onCancel?() }
        stack.addArrangedSubview(cancelBtn)

        let copyBtn = CaptureHoverButton(title: "复制") { [weak self] in self?.onCopy?() }
        copyBtn.image = CaptureIconFactory.image(.checkmark, pointSize: 13, tint: CaptureHUDStyle.primaryButtonInk)
        copyBtn.imagePosition = .imageLeading
        copyBtn.imageHugsTitle = true
        copyBtn.font = .systemFont(ofSize: 11.5, weight: .semibold)
        copyBtn.contentTintColor = CaptureHUDStyle.primaryButtonInk
        copyBtn.hoverTooltip = CaptureTooltipInfo(title: "完成并复制", shortcut: "↩", detail: "合成标注并写入剪贴板")
        copyBtn.onHoverChanged = { [weak self] sender, entered in
            self?.onHoverTooltip?(entered ? sender.hoverTooltip : nil, entered ? sender : nil)
        }
        copyBtn.layer?.cornerRadius = 8
        copyBtn.layer?.cornerCurve = .continuous
        copyBtn.persistentBackgroundColor = CaptureHUDStyle.primaryButtonFill.cgColor
        copyBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            copyBtn.widthAnchor.constraint(equalToConstant: 58),
            copyBtn.heightAnchor.constraint(equalToConstant: 27)
        ])
        stack.addArrangedSubview(copyBtn)
    }

    private func buildSubBarShell() {
        CaptureHUDStyle.apply(to: subPanel, radius: 10)
        subPanel.isHidden = true
        addSubview(subPanel)

        subStack.orientation = .horizontal
        subStack.alignment = .centerY
        subStack.spacing = 6
        subStack.translatesAutoresizingMaskIntoConstraints = false
        subPanel.addSubview(subStack)

        NSLayoutConstraint.activate([
            subStack.leadingAnchor.constraint(equalTo: subPanel.leadingAnchor, constant: 10),
            subStack.trailingAnchor.constraint(lessThanOrEqualTo: subPanel.trailingAnchor, constant: -10),
            subStack.centerYAnchor.constraint(equalTo: subPanel.centerYAnchor)
        ])
    }

    private func rebuildSubBar() {
        subStack.arrangedSubviews.forEach { view in
            subStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        variantButtons.removeAll()
        stepStyleButtons.removeAll()
        textStyleButtons.removeAll()
        redactShapeButtons.removeAll()
        colorButtons.removeAll()
        sizeButtons.removeAll()

        guard let tool = activeSubBarTool else {
            needsLayout = true
            return
        }

        // Only show sub-variant switcher when arming a drawing tool (not when inspecting an existing shape)
        let slot = CapturePrimarySlot.slot(for: tool)
        if selectedTool != nil, slot.variants.count > 1 {
            for variant in slot.variants {
                let btn = makeSubOptionButton(title: variant.title, minWidth: 46) { [weak self] in
                    self?.selectedTool = variant
                    self?.onSelectTool?(variant)
                }
                variantButtons[variant] = btn
                subStack.addArrangedSubview(btn)
            }
            subStack.addArrangedSubview(CaptureHUDStyle.makeSeparator(height: 14))
        }

        if tool == .stepBadge {
            for st in CaptureStepBadgeStyle.allCases {
                let btn = makeSubOptionButton(title: st.title, minWidth: 40) { [weak self] in
                    self?.selectedStepStyle = st
                    self?.onSelectStepStyle?(st)
                }
                stepStyleButtons[st] = btn
                subStack.addArrangedSubview(btn)
            }
            subStack.addArrangedSubview(CaptureHUDStyle.makeSeparator(height: 14))
        }

        if tool == .text {
            for st in CaptureTextStyle.allCases {
                let btn = makeSubOptionButton(title: st.title, minWidth: 44) { [weak self] in
                    self?.selectedTextStyle = st
                    self?.onSelectTextStyle?(st)
                }
                textStyleButtons[st] = btn
                subStack.addArrangedSubview(btn)
            }
            subStack.addArrangedSubview(CaptureHUDStyle.makeSeparator(height: 14))
        }

        if tool == .mosaic || tool == .blur {
            for sh in CaptureRedactShape.allCases {
                let btn = makeSubOptionButton(title: sh.title, minWidth: 40) { [weak self] in
                    self?.selectedRedactShape = sh
                    self?.onSelectRedactShape?(sh)
                }
                redactShapeButtons[sh] = btn
                subStack.addArrangedSubview(btn)
            }
            subStack.addArrangedSubview(CaptureHUDStyle.makeSeparator(height: 14))
        }

        if tool != .mosaic && tool != .blur && tool != .spotlight {
            for swatch in CaptureColorSwatch.presets {
                let btn = CaptureHoverButton { [weak self] in
                    self?.selectedColorHex = swatch.hex
                    self?.onSelectColor?(swatch.hex)
                }
                btn.toolTip = swatch.name
                btn.layer?.cornerRadius = 7.5
                btn.persistentBackgroundColor = swatch.cgColor
                btn.hoverFillColor = swatch.nsColor
                btn.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    btn.widthAnchor.constraint(equalToConstant: 15),
                    btn.heightAnchor.constraint(equalToConstant: 15)
                ])
                colorButtons[swatch.hex] = btn
                subStack.addArrangedSubview(btn)
            }
            subStack.addArrangedSubview(CaptureHUDStyle.makeSeparator(height: 14))
        }

        for preset in CaptureSizePreset.allCases {
            let btn = makeSubOptionButton(title: preset.label(for: tool), minWidth: 24) { [weak self] in
                self?.selectedSizePreset = preset
                self?.onSelectSizePreset?(preset)
            }
            btn.font = .systemFont(ofSize: 10.5, weight: .medium)
            sizeButtons[preset] = btn
            subStack.addArrangedSubview(btn)
        }

        needsLayout = true
    }

    private func makeSubOptionButton(title: String, minWidth: CGFloat, action: @escaping () -> Void) -> CaptureHoverButton {
        let btn = CaptureHoverButton(title: title, onAction: action)
        btn.font = .systemFont(ofSize: 11, weight: .medium)
        btn.contentTintColor = CaptureHUDStyle.primaryInk
        btn.layer?.cornerRadius = 6
        btn.layer?.cornerCurve = .continuous
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 22),
            btn.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth)
        ])
        return btn
    }

    private func makeIconButton(
        icon: CaptureIconKind,
        tint: NSColor? = nil,
        hoverFill: NSColor? = nil,
        tooltip: CaptureTooltipInfo,
        action: @escaping () -> Void
    ) -> CaptureHoverButton {
        let btn = CaptureHoverButton()
        configureIconButton(btn, icon: icon, tint: tint, hoverFill: hoverFill, tooltip: tooltip, action: action)
        return btn
    }

    private func configureIconButton(
        _ btn: CaptureHoverButton,
        icon: CaptureIconKind,
        tint: NSColor? = nil,
        hoverFill: NSColor? = nil,
        tooltip: CaptureTooltipInfo,
        action: @escaping () -> Void
    ) {
        btn.title = ""
        btn.onAction = action
        btn.image = CaptureIconFactory.image(icon, pointSize: 17, tint: tint ?? CaptureHUDStyle.primaryInk)
        if let hoverFill {
            btn.hoverFillColor = hoverFill
        }
        btn.hoverTooltip = tooltip
        btn.onHoverChanged = { [weak self] sender, entered in
            self?.onHoverTooltip?(entered ? sender.hoverTooltip : nil, entered ? sender : nil)
        }
        btn.layer?.cornerRadius = 7.5
        btn.layer?.cornerCurve = .continuous
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 28),
            btn.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func refreshSlotButtons(forceIcons: Bool) {
        let activeSlot = selectedTool.map { CapturePrimarySlot.slot(for: $0) }
        for (slot, btn) in slotButtons {
            let active = (slot == activeSlot)
            let displayTool = active ? (selectedTool ?? slot.defaultTool) : (rememberedVariant[slot] ?? slot.defaultTool)
            let iconKind = displayTool.vectorIconKind
            let prev = slotDisplayedIcon[slot]
            if forceIcons || prev?.0 != iconKind || prev?.1 != active {
                let ink = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.primaryInk
                btn.image = CaptureIconFactory.image(iconKind, pointSize: 17, tint: ink)
                slotDisplayedIcon[slot] = (iconKind, active)
            }
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
        }
    }

    private func refreshSubBarHighlights() {
        for (variant, btn) in variantButtons {
            let active = (variant == selectedTool)
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.secondaryInk
        }
        for (st, btn) in stepStyleButtons {
            let active = (st == selectedStepStyle)
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.secondaryInk
        }
        for (st, btn) in textStyleButtons {
            let active = (st == selectedTextStyle)
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.secondaryInk
        }
        for (sh, btn) in redactShapeButtons {
            let active = (sh == selectedRedactShape)
            btn.persistentBackgroundColor = active ? CaptureHUDStyle.activeFill.cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? CaptureHUDStyle.activeInk : CaptureHUDStyle.secondaryInk
        }
        for (hex, btn) in colorButtons {
            let active = (hex == selectedColorHex)
            btn.layer?.borderWidth = active ? 2.2 : 0.9
            btn.layer?.borderColor = active
                ? CaptureHUDStyle.primaryInk.cgColor
                : CaptureHUDStyle.borderColor.cgColor
        }
        for (preset, btn) in sizeButtons {
            let active = (preset == selectedSizePreset)
            btn.persistentBackgroundColor = active
                ? CaptureHUDStyle.secondaryPillFill.cgColor
                : NSColor.clear.cgColor
            btn.contentTintColor = active ? CaptureHUDStyle.primaryInk : CaptureHUDStyle.secondaryInk
        }
    }
}
