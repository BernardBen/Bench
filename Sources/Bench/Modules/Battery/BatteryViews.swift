import SwiftUI

@MainActor
struct BatterySettingsView: View {
    @ObservedObject var module: BatteryModule

    private enum ThresholdOption: Int, CaseIterable, Identifiable {
        case p15 = 15
        case p20 = 20
        case p30 = 30

        var id: Int { rawValue }
        var label: String { "\(rawValue)%" }
    }

    private var trailingStatus: String {
        if module.isRefreshing { return "正在刷新…" }
        if let date = module.lastUpdatedAt {
            return "更新于 \(date.formatted(date: .omitted, time: .standard))"
        }
        return module.isEnabled ? "等待扫描" : "未启用"
    }

    private var thresholdBinding: Binding<ThresholdOption> {
        Binding(
            get: { ThresholdOption(rawValue: module.lowBatteryThreshold) ?? .p20 },
            set: { module.lowBatteryThreshold = $0.rawValue }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "电量监控",
                subtitle: "显示蓝牙耳机、键盘与鼠标电量，点击顶部菜单栏图标下拉即可查看。",
                icon: "battery.75",
                tint: BenchTheme.battery
            ) {
                Toggle(isOn: $module.isEnabled) {
                    Text(module.isEnabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用蓝牙电量监控")
                .tint(BenchTheme.battery)
            }

            SettingsGroup(title: "已连接蓝牙设备", trailing: trailingStatus) {
                if module.devices.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(BenchTheme.tertiary)
                            .frame(width: 24)
                        Text("暂未检测到支持电量显示的蓝牙设备。")
                            .font(.system(size: 12))
                            .foregroundStyle(BenchTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else {
                    ForEach(Array(module.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            SettingsDivider()
                        }
                        BatteryDeviceRow(device: device, lowThreshold: module.lowBatteryThreshold)
                    }
                }

                SettingsDivider()

                HStack(spacing: 12) {
                    Text("仅显示支持电量上报的蓝牙设备，无需额外权限。")
                        .font(.system(size: 11))
                        .foregroundStyle(BenchTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(module.isRefreshing ? "刷新中…" : "立即刷新") {
                        module.refreshNow()
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(!module.isEnabled || module.isRefreshing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            SettingsGroup(title: "菜单栏与提醒") {
                SettingsRow(
                    title: "在菜单栏下拉中显示",
                    subtitle: "点击菜单栏 Bench 图标即可查看蓝牙设备电量。"
                ) {
                    Toggle("", isOn: $module.showInMenuBar)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.battery)
                }

                SettingsDivider()

                SettingsRow(
                    title: "低电量弹窗提醒",
                    subtitle: "设备低电量时发送系统提醒（需开启通知权限）。"
                ) {
                    Toggle("", isOn: $module.lowBatteryAlertEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.battery)
                }

                SettingsDivider()

                SettingsRow(
                    title: "低电量阈值",
                    subtitle: "电量低于或等于该值时标红提示。"
                ) {
                    BenchSegmentedControl(
                        options: ThresholdOption.allCases,
                        selection: thresholdBinding,
                        title: { $0.label },
                        accessibilityLabel: "低电量阈值",
                        tint: BenchTheme.battery
                    )
                    .frame(width: 186)
                }
            }
        }
        .onAppear {
            module.refreshIfStale(maxAge: 10)
        }
    }
}

private struct BatteryDeviceRow: View {
    let device: BluetoothBatteryDevice
    let lowThreshold: Int

    private func levelTint(for percent: Int, charging: Bool = false) -> Color {
        if charging { return BenchTheme.success }
        if percent <= lowThreshold { return BenchTheme.danger }
        if percent <= 35 { return BenchTheme.warning }
        return BenchTheme.battery
    }

    private var iconTint: Color {
        if device.isLowBattery(threshold: lowThreshold) { return BenchTheme.danger }
        return BenchTheme.battery
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            GlyphTile(
                symbol: device.kind.symbol(hasEarbudParts: device.reading.hasEarbudParts),
                tint: iconTint,
                size: 32,
                radius: 8.5
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(device.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                        .lineLimit(1)
                    InfoPill(text: device.kind.title, tint: BenchTheme.secondary)
                    if device.reading.isCharging {
                        InfoPill(text: "充电中", icon: "bolt.fill", tint: BenchTheme.success)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if device.reading.hasEarbudParts {
                HStack(spacing: 6) {
                    if let left = device.reading.left {
                        InfoPill(text: "左 \(left)%", tint: levelTint(for: left))
                    }
                    if let right = device.reading.right {
                        InfoPill(text: "右 \(right)%", tint: levelTint(for: right))
                    }
                    if let box = device.reading.caseLevel {
                        InfoPill(text: "盒 \(box)%", tint: levelTint(for: box))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            } else if let level = device.reading.main {
                let tint = levelTint(for: level, charging: device.reading.isCharging)
                HStack(spacing: 8) {
                    BatteryGaugeBar(level: level, tint: tint)
                    Text("\(level)%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .frame(minWidth: 36, alignment: .trailing)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct BatteryGaugeBar: View {
    let level: Int
    let tint: Color

    var body: some View {
        let clamped = CGFloat(min(max(level, 0), 100)) / 100.0
        ZStack(alignment: .leading) {
            Capsule()
                .fill(BenchTheme.controlTrack)
            Capsule()
                .fill(tint)
                .frame(width: max(4, 52 * clamped))
        }
        .frame(width: 52, height: 5)
    }
}
