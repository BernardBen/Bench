import SwiftUI
import AppKit
import Carbon.HIToolbox

@MainActor
final class WindowSplitPickerController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let state = PickerState()

    private var onApplyHandler: ((WindowSplitPreset, [WindowTilingController.OpenWindowCandidate?], NSScreen?) -> Void)?
    private var onRestoreAllHandler: (() -> Void)?
    private var onRemoveActiveMemberHandler: ((AXWindowKey) -> Void)?
    private var onRefreshHandler: (() -> [WindowTilingController.OpenWindowCandidate])?
    private var onOpenPermissionsHandler: (() -> Void)?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    @MainActor
    final class PickerState: ObservableObject {
        @Published var session = WindowSplitPickerSession<AXWindowKey>(
            preset: WindowSplitPreset(rawValue: Defaults.windowSplitPreset) ?? .leftRight
        )
        @Published var candidates: [WindowTilingController.OpenWindowCandidate] = []
        @Published var accessibilityGranted: Bool = AXIsProcessTrusted()
        @Published var shortcutDisplay: String = ""
        @Published var restoreShortcutDisplay: String = ""
        @Published var activePreset: WindowSplitPreset?
        @Published var activeMembers: [WindowSplitGroupMember<AXWindowKey>] = []
        @Published var canRestore: Bool = false
        weak var targetScreen: NSScreen?
    }

    func toggle(
        initialPreset: WindowSplitPreset? = nil,
        shortcutDisplay: String,
        restoreShortcutDisplay: String,
        activePreset: WindowSplitPreset?,
        activeMembers: [WindowSplitGroupMember<AXWindowKey>],
        canRestore: Bool,
        enumerate: @escaping () -> [WindowTilingController.OpenWindowCandidate],
        onApply: @escaping (WindowSplitPreset, [WindowTilingController.OpenWindowCandidate?], NSScreen?) -> Void,
        onRestoreAll: @escaping () -> Void,
        onRemoveActiveMember: @escaping (AXWindowKey) -> Void,
        onOpenPermissions: @escaping () -> Void
    ) {
        if isVisible {
            hide()
        } else {
            show(
                initialPreset: initialPreset,
                shortcutDisplay: shortcutDisplay,
                restoreShortcutDisplay: restoreShortcutDisplay,
                activePreset: activePreset,
                activeMembers: activeMembers,
                canRestore: canRestore,
                enumerate: enumerate,
                onApply: onApply,
                onRestoreAll: onRestoreAll,
                onRemoveActiveMember: onRemoveActiveMember,
                onOpenPermissions: onOpenPermissions
            )
        }
    }

    func show(
        initialPreset: WindowSplitPreset? = nil,
        shortcutDisplay: String,
        restoreShortcutDisplay: String,
        activePreset: WindowSplitPreset?,
        activeMembers: [WindowSplitGroupMember<AXWindowKey>],
        canRestore: Bool,
        enumerate: @escaping () -> [WindowTilingController.OpenWindowCandidate],
        onApply: @escaping (WindowSplitPreset, [WindowTilingController.OpenWindowCandidate?], NSScreen?) -> Void,
        onRestoreAll: @escaping () -> Void,
        onRemoveActiveMember: @escaping (AXWindowKey) -> Void,
        onOpenPermissions: @escaping () -> Void
    ) {
        onApplyHandler = onApply
        onRestoreAllHandler = onRestoreAll
        onRemoveActiveMemberHandler = onRemoveActiveMember
        onRefreshHandler = enumerate
        onOpenPermissionsHandler = onOpenPermissions

        let preset = initialPreset ?? WindowSplitPreset(rawValue: Defaults.windowSplitPreset) ?? .leftRight
        Defaults.windowSplitPreset = preset.rawValue
        state.session = WindowSplitPickerSession<AXWindowKey>(preset: preset)
        state.shortcutDisplay = shortcutDisplay
        state.restoreShortcutDisplay = restoreShortcutDisplay
        state.activePreset = activePreset
        state.activeMembers = activeMembers
        state.canRestore = canRestore

        let screen = screenUnderMouse()
        state.targetScreen = screen
        refreshCandidates()

        let activePanel = ensurePanel()
        position(activePanel, on: screen)

        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        activePanel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func syncActiveState(
        preset: WindowSplitPreset?,
        members: [WindowSplitGroupMember<AXWindowKey>],
        canRestore: Bool
    ) {
        state.activePreset = preset
        state.activeMembers = members
        state.canRestore = canRestore
    }

    func hide() {
        removeKeyMonitor()
        panel?.orderOut(nil)
        // Release transient AXUIElement references and app icons immediately when idle.
        state.candidates = []
        state.targetScreen = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func refreshCandidates() {
        state.accessibilityGranted = AXIsProcessTrusted()
        state.candidates = onRefreshHandler?() ?? []
    }

    private func selectPreset(_ preset: WindowSplitPreset) {
        Defaults.windowSplitPreset = preset.rawValue
        state.session.switchPreset(preset)
    }

    private func toggleCandidate(_ candidate: WindowTilingController.OpenWindowCandidate) {
        let completed = state.session.toggleAssign(candidate.id)
        if completed {
            commitCurrentSelection()
        }
    }

    private func commitCurrentSelection() {
        let map = Dictionary(uniqueKeysWithValues: state.candidates.map { ($0.id, $0) })
        let selections = state.session.slots.map { key -> WindowTilingController.OpenWindowCandidate? in
            guard let key else { return nil }
            return map[key]
        }
        let preset = state.session.preset
        let screen = state.targetScreen
        hide()
        onApplyHandler?(preset, selections, screen)
    }

    private func restoreAllFromPicker() {
        hide()
        onRestoreAllHandler?()
    }

    private func removeActiveMemberFromPicker(_ id: AXWindowKey) {
        hide()
        onRemoveActiveMemberHandler?(id)
    }

    private func openPermissionsFromPicker() {
        hide()
        onOpenPermissionsHandler?()
    }

    private func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func position(_ panel: NSPanel, on screen: NSScreen?) {
        guard let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        let x = Foundation.round(visible.minX + (visible.width - size.width) / 2)
        let y = Foundation.round(visible.minY + (visible.height - size.height) * 0.56)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let created = SplitPickerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 612, height: 500),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.hidesOnDeactivate = false
        created.isMovableByWindowBackground = true
        created.delegate = self

        let rootView = WindowSplitPickerView(
            state: state,
            onSelectPreset: { [weak self] preset in self?.selectPreset(preset) },
            onSelectSlot: { [weak self] idx in self?.state.session.selectSlot(idx) },
            onClearSlot: { [weak self] idx in self?.state.session.clearSlot(idx) },
            onToggleCandidate: { [weak self] cand in self?.toggleCandidate(cand) },
            onRestoreAll: { [weak self] in self?.restoreAllFromPicker() },
            onRemoveActiveMember: { [weak self] id in self?.removeActiveMemberFromPicker(id) },
            onRefresh: { [weak self] in self?.refreshCandidates() },
            onApply: { [weak self] in self?.commitCurrentSelection() },
            onOpenPermissions: { [weak self] in self?.openPermissionsFromPicker() },
            onClose: { [weak self] in self?.hide() }
        )
        created.contentView = NSHostingView(rootView: rootView)
        panel = created
        return created
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self,
                  let panel = self.panel,
                  panel.isVisible,
                  panel.isKeyWindow,
                  event.window === panel else {
                return event
            }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape:
            hide()
            return nil
        case kVK_Tab:
            let all = WindowSplitPreset.allCases
            if let currentIdx = all.firstIndex(of: state.session.preset) {
                let next = all[(currentIdx + 1) % all.count]
                selectPreset(next)
            }
            return nil
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if state.session.filledCount >= 1 {
                commitCurrentSelection()
                return nil
            }
            return event
        default:
            break
        }

        if flags.isEmpty,
           let ch = event.charactersIgnoringModifiers,
           let number = Int(ch),
           (1...9).contains(number) {
            let idx = number - 1
            if idx < state.candidates.count {
                toggleCandidate(state.candidates[idx])
                return nil
            }
        }

        return event
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }
}

private final class SplitPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct WindowSplitPickerView: View {
    @ObservedObject var state: WindowSplitPickerController.PickerState
    let onSelectPreset: (WindowSplitPreset) -> Void
    let onSelectSlot: (Int) -> Void
    let onClearSlot: (Int) -> Void
    let onToggleCandidate: (WindowTilingController.OpenWindowCandidate) -> Void
    let onRestoreAll: () -> Void
    let onRemoveActiveMember: (AXWindowKey) -> Void
    let onRefresh: () -> Void
    let onApply: () -> Void
    let onOpenPermissions: () -> Void
    let onClose: () -> Void

    @State private var hoveredID: AXWindowKey?

    private var candidateMap: [AXWindowKey: WindowTilingController.OpenWindowCandidate] {
        Dictionary(uniqueKeysWithValues: state.candidates.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if !state.activeMembers.isEmpty {
                activeGroupBar
            }
            presetRow
            Divider().overlay(Color.white.opacity(0.08))
            slotBar
            Divider().overlay(Color.white.opacity(0.08))
            windowList
            Divider().overlay(Color.white.opacity(0.08))
            footerBar
        }
        .frame(width: 612, height: 500)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x161B24), Color(hex: 0x0B0E14)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(BenchTheme.windowTiling)
            Text("组合分屏")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
            if !state.shortcutDisplay.isEmpty {
                KeyCap(text: state.shortcutDisplay)
            }
            Spacer()

            if state.canRestore {
                Button(action: onRestoreAll) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("还原上次分屏")
                            .font(.system(size: 11.5, weight: .medium))
                        if !state.restoreShortcutDisplay.isEmpty {
                            Text(state.restoreShortcutDisplay)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("将上次分屏的所有窗口恢复至分屏前位置与尺寸")
            }

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("刷新已打开窗口列表")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var activeGroupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(BenchTheme.windowTiling)
                        .frame(width: 6, height: 6)
                    Text("当前分屏 · \(state.activePreset?.title ?? "进行中")")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.trailing, 2)

                ForEach(state.activeMembers, id: \.id) { member in
                    HStack(spacing: 5) {
                        Text(member.appName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Button {
                            onRemoveActiveMember(member.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .buttonStyle(.plain)
                        .help(state.activeMembers.count == 3 ? "移出「\(member.appName)」并将剩余两窗调整为左右分屏" : "移出「\(member.appName)」并退出当前分屏")
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(BenchTheme.windowTiling.opacity(0.16)))
                    .overlay(Capsule().strokeBorder(BenchTheme.windowTiling.opacity(0.4), lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 9)
        }
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            ForEach(WindowSplitPreset.allCases) { preset in
                let selected = state.session.preset == preset
                Button {
                    onSelectPreset(preset)
                } label: {
                    HStack(spacing: 7) {
                        SplitPresetGlyph(preset: preset, selected: selected)
                        Text(preset.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : .white.opacity(0.7))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? BenchTheme.windowTiling.opacity(0.18) : Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? BenchTheme.windowTiling.opacity(0.75) : Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var slotBar: some View {
        let map = candidateMap
        let labels = state.session.preset.slotLabels
        return HStack(spacing: 8) {
            ForEach(0..<labels.count, id: \.self) { index in
                let assignedKey = state.session.slots[index]
                let candidate = assignedKey.flatMap { map[$0] }
                let isActive = state.session.activeSlotIndex == index
                Button {
                    onSelectSlot(index)
                } label: {
                    HStack(spacing: 7) {
                        Text("\(index + 1)")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(isActive ? Color(hex: 0x0A1018) : .white.opacity(0.75))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(isActive ? BenchTheme.windowTiling : Color.white.opacity(0.14)))

                        if let candidate {
                            if let icon = candidate.appIcon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            }
                            Text(candidate.appName)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                onClearSlot(index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("选择\(labels[index])窗口")
                                .font(.system(size: 11.5))
                                .foregroundStyle(isActive ? .white.opacity(0.85) : .white.opacity(0.42))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isActive ? BenchTheme.windowTiling.opacity(0.12) : Color.white.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isActive ? BenchTheme.windowTiling.opacity(0.65) : Color.white.opacity(0.08),
                                style: StrokeStyle(lineWidth: 1, dash: candidate == nil ? [4, 3] : [])
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var windowList: some View {
        if !state.accessibilityGranted {
            VStack(spacing: 10) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(BenchTheme.warning)
                Text("需要「辅助功能」权限才能读取和排列其他窗口")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                Button("前往开启", action: onOpenPermissions)
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.accent, compact: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.candidates.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "macwindow")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.white.opacity(0.28))
                Text("当前没有可分屏的打开窗口")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(state.candidates.enumerated()), id: \.element.id) { index, candidate in
                        candidateRow(candidate, index: index)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func candidateRow(_ candidate: WindowTilingController.OpenWindowCandidate, index: Int) -> some View {
        let assignedSlot = state.session.slotIndex(for: candidate.id)
        let isHovering = hoveredID == candidate.id
        let labels = state.session.preset.slotLabels

        return Button {
            onToggleCandidate(candidate)
        } label: {
            HStack(spacing: 11) {
                if let icon = candidate.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 26, height: 26)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.appName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                    Text(candidate.windowTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.52))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let assignedSlot {
                    Text("\(assignedSlot + 1) · \(labels[assignedSlot])")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0A1018))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(BenchTheme.windowTiling))
                } else if index < 9 {
                    KeyCap(text: "\(index + 1)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        assignedSlot != nil
                        ? BenchTheme.windowTiling.opacity(0.14)
                        : (isHovering ? Color.white.opacity(0.06) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        assignedSlot != nil ? BenchTheme.windowTiling.opacity(0.45) : Color.clear,
                        lineWidth: 0.9
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredID = hovering ? candidate.id : (hoveredID == candidate.id ? nil : hoveredID)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Text("点击窗口或按数字键 1–9 依次填入 · Tab 切换布局 · Esc 取消")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.46))
                .lineLimit(1)
            Spacer()
            Button("立即应用", action: onApply)
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.windowTiling, compact: true))
                .disabled(state.session.filledCount == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color.white.opacity(0.025))
    }
}

struct SplitPresetGlyph: View {
    let preset: WindowSplitPreset
    let selected: Bool
    var adaptToTheme: Bool = false

    private var strokeColor: Color {
        if selected {
            return BenchTheme.windowTiling.opacity(0.85)
        }
        return adaptToTheme ? BenchTheme.strokeStrong : Color.white.opacity(0.32)
    }

    private var fillColor: Color {
        if selected {
            return BenchTheme.windowTiling.opacity(0.32)
        }
        return adaptToTheme ? BenchTheme.tertiary.opacity(0.28) : Color.white.opacity(0.14)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 1)

            switch preset {
            case .leftRight:
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                    RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                }
                .padding(3)

            case .leftMainRightSide:
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                        .frame(width: 10.5)
                    RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                }
                .padding(3)

            case .threeColumns:
                HStack(spacing: 1.5) {
                    RoundedRectangle(cornerRadius: 1).fill(fillColor)
                    RoundedRectangle(cornerRadius: 1).fill(fillColor)
                    RoundedRectangle(cornerRadius: 1).fill(fillColor)
                }
                .padding(3)

            case .mainAndStack:
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5).fill(fillColor)
                    VStack(spacing: 1.5) {
                        RoundedRectangle(cornerRadius: 1).fill(fillColor)
                        RoundedRectangle(cornerRadius: 1).fill(fillColor)
                    }
                }
                .padding(3)
            }
        }
        .frame(width: 24, height: 17)
    }
}
