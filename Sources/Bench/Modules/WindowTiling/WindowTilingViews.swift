import SwiftUI
import AppKit
import Carbon.HIToolbox

@MainActor
struct WindowTilingSettingsView: View {
    @ObservedObject var module: WindowTilingModule
    @ObservedObject private var hotKeys: WindowTilingHotKeys
    @ObservedObject private var permissions = PermissionCenter.shared
    var onOpenPermissions: (() -> Void)? = nil
    var onOpenShortcuts: (() -> Void)? = nil

    init(
        module: WindowTilingModule,
        onOpenPermissions: (() -> Void)? = nil,
        onOpenShortcuts: (() -> Void)? = nil
    ) {
        self.module = module
        self._hotKeys = ObservedObject(wrappedValue: module.hotKeys)
        self.onOpenPermissions = onOpenPermissions
        self.onOpenShortcuts = onOpenShortcuts
    }

    private var accessibilityMissing: Bool {
        permissions.lastCheckedAt != nil && permissions.state(for: .accessibility) != .granted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "窗口分屏",
                subtitle: "多窗组合分屏与整组还原。",
                icon: "rectangle.split.2x1",
                tint: BenchTheme.windowTiling
            ) {
                Toggle(isOn: $module.isEnabled) {
                    Text(module.isEnabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用窗口分屏")
                .tint(BenchTheme.windowTiling)
            }

            if accessibilityMissing {
                GlassPanel(padding: 0, radius: 12) {
                    SettingsRow(
                        title: "需要辅助功能权限",
                        subtitle: "开启后即可使用组合分屏与整组还原。",
                        icon: "hand.raised",
                        tint: BenchTheme.warning
                    ) {
                        Button("前往授权") {
                            onOpenPermissions?()
                        }
                        .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.accent, compact: true))
                    }
                }
            }

            SettingsGroup(title: "组合分屏") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("点击下方任意布局，即可直接选择窗口并快速分屏。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.tertiary)

                    HStack(spacing: 8) {
                        ForEach(WindowSplitPreset.allCases) { preset in
                            SplitPresetCardButton(
                                preset: preset,
                                selected: module.activePreset == preset,
                                enabled: module.isEnabled
                            ) {
                                module.openSplitPicker(preset: preset)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if !module.activeMembers.isEmpty {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前分屏 · \(module.activePreset?.title ?? "进行中")")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(BenchTheme.secondary)
                        HStack(spacing: 6) {
                            ForEach(module.activeMembers, id: \.id) { member in
                                HStack(spacing: 5) {
                                    Text(member.appName)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(BenchTheme.text)
                                        .lineLimit(1)
                                    Button {
                                        module.removeFromActiveSplit(member.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(BenchTheme.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(BenchTheme.windowTiling.opacity(0.12)))
                                .overlay(Capsule().strokeBorder(BenchTheme.windowTiling.opacity(0.38), lineWidth: 0.8))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                SettingsDivider()

                HStack(spacing: 10) {
                    ShortcutBadgeLink(
                        label: "组合分屏",
                        text: hotKeys.pickerCombo.display,
                        tint: BenchTheme.windowTiling,
                        action: onOpenShortcuts
                    )

                    ShortcutBadgeLink(
                        label: "还原分屏",
                        text: hotKeys.restoreCombo.display,
                        tint: BenchTheme.windowTiling,
                        action: onOpenShortcuts
                    )

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            SettingsGroup(title: "布局") {
                SettingsRow(
                    title: "窗口间距",
                    subtitle: "分屏窗口与屏幕边缘及相邻窗口之间的留白。"
                ) {
                    BenchSegmentedControl(
                        options: WindowTilingGap.allCases,
                        selection: $module.gap,
                        title: { $0.title },
                        accessibilityLabel: "窗口间距",
                        tint: BenchTheme.windowTiling
                    )
                    .frame(width: 222)
                }
            }
        }
    }
}

@MainActor
struct WindowTilingShortcutRecorder: View {
    @ObservedObject var hotKeys: WindowTilingHotKeys
    let kind: WindowTilingShortcutKind

    @State private var recording = false
    @State private var hovering = false
    @State private var monitor: Any?

    var body: some View {
        let combo = hotKeys.combo(for: kind)
        let error = hotKeys.registrationErrors[kind]

        HStack(spacing: 8) {
            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Text(recording ? "按下快捷键…" : combo.display)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(recording ? BenchTheme.accent : BenchTheme.text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(minWidth: 74)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                recording
                                ? BenchTheme.accentSoft
                                : (hovering ? BenchTheme.rowHover : BenchTheme.controlTrack)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                recording
                                ? BenchTheme.accent.opacity(0.6)
                                : (hovering ? BenchTheme.accent.opacity(0.42) : BenchTheme.strokeStrong),
                                style: StrokeStyle(lineWidth: 0.85, dash: recording ? [3, 3] : [])
                            )
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)

            if recording {
                Button {
                    stopRecording()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(IconButtonStyle(size: 22))
            } else if let error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(BenchTheme.danger)
                    .help(error)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        guard !recording else { return }
        recording = true
        hotKeys.setRecordingSuspended(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            if event.keyCode == UInt16(kVK_Delete),
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            if let recorded = KeyCombo.from(event: event) {
                hotKeys.set(recorded, for: kind)
                stopRecording()
                return nil
            }
            return nil
        }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording {
            hotKeys.setRecordingSuspended(false)
        }
    }
}

private struct SplitPresetCardButton: View {
    let preset: WindowSplitPreset
    let selected: Bool
    let enabled: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                SplitPresetGlyph(
                    preset: preset,
                    selected: selected || hovering,
                    adaptToTheme: true
                )
                Text(preset.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(selected ? BenchTheme.windowTiling : BenchTheme.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        selected
                        ? BenchTheme.windowTiling.opacity(0.12)
                        : (hovering ? BenchTheme.windowTiling.opacity(0.065) : BenchTheme.controlTrack)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected
                        ? BenchTheme.windowTiling.opacity(0.65)
                        : (hovering ? BenchTheme.windowTiling.opacity(0.42) : BenchTheme.strokeStrong),
                        lineWidth: 0.85
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = enabled && $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("点击选择窗口并应用「\(preset.title)」")
    }
}
