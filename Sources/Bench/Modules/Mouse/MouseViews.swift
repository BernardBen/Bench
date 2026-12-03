import SwiftUI
import AppKit

struct MouseSettingsView: View {
    private enum GestureButtonOption: Int, CaseIterable, Identifiable {
        case back = 3
        case forward = 4

        var id: Int { rawValue }
        var title: String { self == .back ? "后侧键" : "前侧键" }
    }

    @ObservedObject var module: MouseModule
    @ObservedObject private var permissions = PermissionCenter.shared

    @AppStorage("mouse.smooth") private var smooth = true
    @AppStorage("mouse.step") private var step = 1.0
    @AppStorage("mouse.duration") private var duration = 0.34
    @AppStorage("mouse.horizontal") private var horizontal = 1.0
    @AppStorage("mouse.invertVertical") private var invertV = false
    @AppStorage("mouse.invertHorizontal") private var invertH = false
    @AppStorage("mouse.gestureButton") private var gestureButton = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var advancedExpanded = false
    @State private var advancedHovering = false
    @State private var confirmReset = false
    @State private var exceptionFeedback: String?
    @State private var speedPreset = MouseSensitivityController.live.currentPreset()

    private var needsPermissionNotice: Bool {
        module.isEnabled && permissions.state(for: .accessibility) != .granted
    }

    private var needsTapNotice: Bool {
        module.isEnabled && permissions.state(for: .accessibility) == .granted && !module.tapInstalled
    }

    private var speedBinding: Binding<MouseSpeedPreset> {
        Binding(
            get: { speedPreset },
            set: { preset in
                speedPreset = preset
                MouseSensitivityController.live.apply(preset)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "鼠标",
                subtitle: "外接鼠标灵敏度、平滑滚动、按键映射与侧键手势。",
                icon: "computermouse",
                tint: BenchTheme.mouse
            ) {
                Toggle(isOn: $module.isEnabled) {
                    Text(module.isEnabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用鼠标功能")
                .tint(BenchTheme.mouse)
            }

            SettingsGroup(title: "指针与滚动") {
                SettingsRow(
                    title: "指针灵敏度",
                    subtitle: "调节外接鼠标移动速度，不影响触控板，也可在菜单栏快速切换。"
                ) {
                    BenchSegmentedControl(
                        options: MouseSpeedPreset.allCases,
                        selection: speedBinding,
                        title: { $0.shortTitle },
                        accessibilityLabel: "指针灵敏度",
                        tint: BenchTheme.mouse
                    )
                    .frame(width: 216)
                }

                SettingsDivider()

                SettingsRow(
                    title: "平滑滚动",
                    subtitle: "让外接鼠标滚轮更顺滑，不影响触控板；按住 ⌘、⌥ 或 ⌃ 时临时暂停。"
                ) {
                    Toggle("", isOn: Binding(get: { smooth }, set: { module.setSmoothEnabled($0) }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.mouse)
                }

                SettingsDivider()

                SliderRow(
                    title: "滚动速度",
                    value: $step,
                    range: 0.3...3.0,
                    defaultValue: 1.0,
                    tint: BenchTheme.mouse,
                    valueText: String(format: "%.2f×", step)
                )
                .disabled(!smooth)
                .opacity(smooth ? 1 : 0.5)

                SettingsDivider()

                SettingsRow(title: "反转滚动方向") {
                    HStack(spacing: 8) {
                        BenchToggleChip(title: "垂直", isOn: $invertV, tint: BenchTheme.mouse)
                        BenchToggleChip(title: "横向", isOn: $invertH, tint: BenchTheme.mouse)
                    }
                }
                .disabled(!smooth)
                .opacity(smooth ? 1 : 0.5)
            }

            SettingsGroup(title: "常用按键") {
                let commonButtons: [MouseButtonID] = [.middle, .back, .forward]
                ForEach(Array(commonButtons.enumerated()), id: \.element.id) { index, button in
                    if index > 0 {
                        SettingsDivider()
                    }
                    actionRow(button.title, selection: module.actionBinding(for: button))
                }

                if needsPermissionNotice || !module.conflicts.isEmpty || needsTapNotice {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        if needsPermissionNotice {
                            Text("平滑滚动与侧键自定义需要辅助功能权限，请前往「系统权限」开启。")
                        }
                        if !module.conflicts.isEmpty {
                            Text("\(module.conflicts.joined(separator: "、")) 正在运行，可能造成滚动或按键冲突。")
                        }
                        if needsTapNotice {
                            Text(actionConfigurationStatus.text)
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }

            GlassPanel(padding: 0, radius: 12) {
                MouseAdvancedHeader(expanded: $advancedExpanded)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(advancedHovering ? BenchTheme.rowHover : Color.clear)
            }
            .onHover { advancedHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: advancedHovering)

            if advancedExpanded {
                advancedSettings
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: advancedExpanded)
        .onAppear {
            speedPreset = MouseSensitivityController.live.currentPreset()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            speedPreset = MouseSensitivityController.live.currentPreset()
        }
        .alert("恢复鼠标默认设置？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) { module.resetDefaults() }
        } message: {
            Text("平滑滚动参数、按键动作、手势和排除列表都会回到初始值。")
        }
    }

    private var actionConfigurationStatus: MouseConfigurationStatus {
        MouseConfigurationStatus(
            isEnabled: module.isEnabled,
            accessibilityGranted: permissions.state(for: .accessibility) == .granted,
            tapInstalled: module.tapInstalled
        )
    }

    private var advancedSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup(title: "滚动微调") {
                SliderRow(
                    title: "动画时长",
                    value: $duration,
                    range: 0.10...0.70,
                    defaultValue: 0.34,
                    tint: BenchTheme.mouse,
                    valueText: "\(Int(duration * 1000)) ms"
                )
                SettingsDivider()
                SliderRow(
                    title: "横向灵敏度",
                    value: $horizontal,
                    range: 0.3...2.5,
                    defaultValue: 1.0,
                    tint: BenchTheme.mouse,
                    valueText: String(format: "%.2f×", horizontal)
                )
            }
            .disabled(!smooth)
            .opacity(smooth ? 1 : 0.5)

            gestureSettings
            exceptionSettings
            maintenanceSettings
        }
    }

    private func actionRow(_ title: String, selection: Binding<String>) -> some View {
        let current = MouseAction(rawValue: selection.wrappedValue) ?? .none
        let actionBinding = Binding<MouseAction>(
            get: { MouseAction(rawValue: selection.wrappedValue) ?? .none },
            set: { selection.wrappedValue = $0.rawValue }
        )
        return SettingsRow(title: title) {
            BenchMenuPicker(
                options: MouseAction.allCases,
                selection: actionBinding,
                title: { $0.title },
                accessibilityLabel: title,
                tint: BenchTheme.mouse,
                width: 164,
                isMuted: current == .none
            )
        }
    }

    private var gestureSettings: some View {
        SettingsGroup(title: "侧键手势") {
            SettingsRow(
                title: "手势按键",
                subtitle: "按住侧键滑动，松开执行手势；不滑动则执行按键动作。"
            ) {
                BenchSegmentedControl(
                    options: GestureButtonOption.allCases,
                    selection: Binding(
                        get: { GestureButtonOption(rawValue: gestureButton) ?? .back },
                        set: { gestureButton = $0.rawValue }
                    ),
                    title: { $0.title },
                    accessibilityLabel: "手势按键",
                    tint: BenchTheme.mouse
                )
                .frame(width: 164)
            }

            ForEach(MouseGestureDirection.allCases) { direction in
                SettingsDivider()
                actionRow(direction.title, selection: module.actionBinding(for: direction))
            }
        }
    }

    private var exceptionSettings: some View {
        SettingsGroup(
            title: "排除的 App",
            trailing: module.disabledApps.isEmpty ? "未添加" : "已添加 \(module.disabledApps.count) 个"
        ) {
            SettingsRow(
                title: "排除的 App",
                subtitle: "这些 App（如虚拟机、远程桌面）使用原始滚动，按键动作不变。"
            ) {
                Button("添加…") {
                    if let feedback = module.chooseAppException() { exceptionFeedback = feedback }
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .accessibilityLabel("添加排除的 App")
            }

            if let exceptionFeedback {
                SettingsDivider()
                Text(exceptionFeedback)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }

            ForEach(module.disabledApps, id: \.self) { bundle in
                SettingsDivider()
                HStack(alignment: .center, spacing: 12) {
                    Text(verbatim: bundle)
                        .font(.system(size: 12))
                        .foregroundStyle(BenchTheme.text)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(bundle)
                    Button("移除") { module.removeException(bundle) }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .accessibilityLabel("移除 \(bundle)")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    private var maintenanceSettings: some View {
        SettingsGroup(title: "状态与重置") {
            HStack(alignment: .center, spacing: 12) {
                Text(module.statusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("恢复默认设置…", role: .destructive) { confirmReset = true }
                    .buttonStyle(GhostButtonStyle(tint: BenchTheme.danger, compact: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

// MARK: - Small controls

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue: Double? = nil
    var tint: Color = BenchTheme.mouse
    let valueText: String

    var body: some View {
        SettingsRow(title: title) {
            BenchPrecisionSlider(
                value: $value,
                range: range,
                valueText: valueText,
                defaultValue: defaultValue,
                tint: tint,
                accessibilityLabel: title
            )
        }
    }
}
