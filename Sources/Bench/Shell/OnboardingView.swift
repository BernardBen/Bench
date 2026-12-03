import SwiftUI
import AppKit

struct OnboardingView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject private var permissions = PermissionCenter.shared
    @State private var step = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                BenchBackground()
                content
                    .padding(28)
            }
            footer
        }
        .frame(width: 600, height: 510)
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case 0: welcome
        case 1: modules
        default: permissionsStep
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x2B2E35), Color(hex: 0x101216)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(BenchTheme.accent)
            }
            .frame(width: 88, height: 88)
            .shadow(color: .black.opacity(0.3), radius: 16, y: 6)

            VStack(spacing: 6) {
                Text("Bench 工作台")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(BenchTheme.text)
                Text("把每天要用的工具，收进一个菜单栏入口。")
                    .font(.system(size: 12))
                    .foregroundStyle(BenchTheme.secondary)
            }

            HStack(spacing: 8) {
                moduleTile(.clipboard)
                moduleTile(.mouse)
                moduleTile(.windowTiling)
                moduleTile(.battery)
            }
            .padding(.top, 2)

            Text("点击菜单栏图标即可使用全部工具，数据仅保存在本机。")
                .font(.system(size: 11))
                .foregroundStyle(BenchTheme.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: .infinity)
    }

    private var modules: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("常用工具，按需开启")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(BenchTheme.text)
            Text("所有功能均可在设置中随时开启或关闭。")
                .font(.system(size: 11.5))
                .foregroundStyle(BenchTheme.tertiary)

            VStack(spacing: 6) {
                onboardingRow(icon: "doc.on.clipboard", tint: BenchTheme.clipboard, title: "剪贴板", detail: "历史、搜索、收藏；自动粘贴需要辅助功能授权。")
                onboardingRow(icon: "computermouse", tint: BenchTheme.mouse, title: "鼠标", detail: "灵敏度调节、平滑滚轮、侧键动作与手势。")
                onboardingRow(icon: "rectangle.split.2x1", tint: BenchTheme.windowTiling, title: "窗口分屏", detail: "快捷键呼出组合分屏，一次排布多个窗口并支持整组还原；调整窗口需要辅助功能授权。")
                onboardingRow(icon: "battery.75", tint: BenchTheme.battery, title: "电量监控", detail: "菜单栏下拉直观显示蓝牙耳机、键盘、鼠标电量，无需额外权限。")
                onboardingRow(icon: "square.grid.3x3", tint: BenchTheme.accent, title: "启动台", detail: "全屏网格浏览与搜索已安装应用。")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("按需选择权限")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(BenchTheme.text)
            Text("也可跳过并在需要时再开启。")
                .font(.system(size: 11.5))
                .foregroundStyle(BenchTheme.tertiary)
            VStack(spacing: 7) {
                PermissionRow(center: permissions, kind: .accessibility)
                PermissionRow(center: permissions, kind: .notifications)
            }
            Text("通知为可选项，不开启不影响正常使用。")
                .font(.system(size: 10))
                .foregroundStyle(BenchTheme.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle()
                        .fill(index == step ? BenchTheme.accent : BenchTheme.text.opacity(0.14))
                        .frame(width: 5, height: 5)
                }
            }
            Spacer()
            if step > 0 {
                Button("上一步") { withAnimation(.easeInOut(duration: 0.2)) { step -= 1 } }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            if step < 2 {
                Button(step == 0 ? "看看模块" : "继续") {
                    withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
            } else {
                Button("开始使用") { finish() }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(BenchTheme.stroke).frame(height: 1)
        }
    }

    private func moduleTile(_ id: ModuleID) -> some View {
        VStack(spacing: 6) {
            GlyphTile(symbol: id.icon, tint: id.tint, size: 38, radius: 11)
            Text(id.title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(BenchTheme.secondary)
        }
        .frame(width: 78, height: 70)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BenchTheme.text.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BenchTheme.stroke, lineWidth: 0.7)
        )
    }

    private func onboardingRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 11) {
            GlyphTile(symbol: icon, tint: tint, size: 32, radius: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(BenchTheme.tertiary)
            }
            Spacer()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(BenchTheme.text.opacity(0.028))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(BenchTheme.stroke, lineWidth: 0.7)
        )
    }

    private func finish() {
        Defaults.hasCompletedOnboarding = true
        app.showOnboarding = false
        app.selectSettingsSection(.launchpad)
    }
}
