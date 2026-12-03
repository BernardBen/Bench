import SwiftUI

@MainActor
struct BenchPermissionsPane: View {
    @ObservedObject var center: PermissionCenter

    private var statusTrailingText: String {
        if center.isChecking { return "正在检查…" }
        if let date = center.lastCheckedAt {
            return "上次检查 \(date.formatted(date: .omitted, time: .standard))"
        }
        return "待检查"
    }

    var body: some View {
        let core = PermissionKind.corePermissions
        let optional = PermissionKind.optionalPermissions
        let checked = center.lastCheckedAt != nil
        let grantedCore = core.filter { center.state(for: $0) == .granted }.count
        let totalCore = core.count
        let missingCore = totalCore - grantedCore

        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "系统权限",
                subtitle: "开启后返回 Bench 会自动刷新状态。",
                icon: "lock.shield",
                tint: BenchTheme.system
            ) {
                Button("重新检查") { center.recheck() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(center.isChecking)
            }

            GlassPanel(padding: 16, radius: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text(!checked ? "正在检查系统权限…" : (missingCore == 0 ? "核心权限已就绪" : "还有 \(missingCore) 项核心权限未开启"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(BenchTheme.text)
                            .lineLimit(1)
                        InfoPill(
                            text: checked ? "已授权 \(grantedCore) / \(totalCore)" : "待检查",
                            tint: (checked && missingCore == 0) ? BenchTheme.success : BenchTheme.accent
                        )
                        Spacer(minLength: 8)
                        Text(statusTrailingText)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(BenchTheme.tertiary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        ForEach(core) { kind in
                            Capsule()
                                .fill(center.state(for: kind) == .granted ? BenchTheme.success : BenchTheme.controlTrack)
                                .frame(height: 5)
                        }
                    }
                    .padding(.top, 10)
                }
            }

            SettingsGroup(title: "核心功能权限") {
                ForEach(Array(core.enumerated()), id: \.element.id) { index, kind in
                    if index > 0 {
                        SettingsDivider()
                    }
                    PermissionItemRow(
                        kind: kind,
                        state: center.state(for: kind),
                        checked: checked,
                        isOptionalSection: false,
                        onOpenSettings: { center.openSettings(kind) },
                        onRequest: { center.request(kind) }
                    )
                }
            }

            SettingsGroup(title: "可选权限", trailing: "不开启不影响使用") {
                ForEach(Array(optional.enumerated()), id: \.element.id) { index, kind in
                    if index > 0 {
                        SettingsDivider()
                    }
                    PermissionItemRow(
                        kind: kind,
                        state: center.state(for: kind),
                        checked: checked,
                        isOptionalSection: true,
                        onOpenSettings: { center.openSettings(kind) },
                        onRequest: { center.request(kind) }
                    )
                }
            }
        }
        .onAppear { center.refresh() }
    }
}

private struct PermissionItemRow: View {
    let kind: PermissionKind
    let state: PermissionState
    let checked: Bool
    let isOptionalSection: Bool
    let onOpenSettings: () -> Void
    let onRequest: () -> Void

    @State private var hovering = false

    private var isGranted: Bool { state == .granted }

    private var pillText: String {
        guard checked else { return "待检查" }
        if isOptionalSection {
            return isGranted ? "已开启" : "未开启 · 可选"
        }
        return state.label
    }

    private var pillTint: Color {
        if isGranted { return BenchTheme.success }
        return isOptionalSection ? BenchTheme.tertiary : BenchTheme.accent
    }

    private var accentStripColor: Color {
        if isGranted { return BenchTheme.success }
        return isOptionalSection ? BenchTheme.strokeStrong : BenchTheme.accent.opacity(0.45)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isGranted ? BenchTheme.success.opacity(0.11) : BenchTheme.controlTrack)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isGranted ? BenchTheme.success.opacity(0.22) : BenchTheme.stroke, lineWidth: 0.8)
                Image(systemName: isGranted ? "checkmark" : kind.icon)
                    .font(.system(size: isGranted ? 13 : 14, weight: isGranted ? .semibold : .medium))
                    .foregroundStyle(isGranted ? BenchTheme.success : (isOptionalSection ? BenchTheme.tertiary : BenchTheme.system))
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 8) {
                    Text(kind.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                        .lineLimit(1)
                        .fixedSize()
                    InfoPill(text: pillText, tint: pillTint)
                }
                Text(kind.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isGranted {
                    Button("系统设置…", action: onOpenSettings)
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .accessibilityLabel("\(kind.title)：打开系统设置")
                } else if isOptionalSection {
                    Button("去开启…", action: onRequest)
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .accessibilityLabel("\(kind.title)：去开启")
                } else {
                    Button(action: onRequest) {
                        HStack(spacing: 4) {
                            Text(state == .denied ? "前往授权" : "授权")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.accent, compact: true))
                    .accessibilityLabel("\(kind.title)：前往授权")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(accentStripColor)
                .frame(width: 3)
                .padding(.vertical, 10)
        }
        .contentShape(Rectangle())
        .background(hovering ? BenchTheme.rowHover : Color.clear)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}
