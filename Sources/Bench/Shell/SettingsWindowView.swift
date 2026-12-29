import SwiftUI
import AppKit

enum SettingsSection: String, CaseIterable, Identifiable {
    case launchpad, clipboard, capture, mouse, windowTiling, battery, storage, general, permissions, shortcuts

    static let primarySections: [SettingsSection] = [.launchpad, .clipboard, .capture, .mouse, .windowTiling, .battery, .storage, .general, .permissions, .shortcuts]

    var primarySection: SettingsSection { self }

    var id: String { rawValue }

    var directoryGroup: SettingsDirectoryGroup {
        switch self {
        case .launchpad, .clipboard, .capture, .mouse, .windowTiling, .battery, .storage: return .tools
        case .general, .permissions, .shortcuts: return .system
        }
    }

    var symbol: String {
        switch self {
        case .launchpad: return "square.grid.3x3"
        case .clipboard: return "doc.on.clipboard"
        case .capture: return "viewfinder"
        case .mouse: return "computermouse"
        case .windowTiling: return "rectangle.split.2x1"
        case .battery: return "battery.75"
        case .storage: return "internaldrive"
        case .general: return "gearshape"
        case .permissions: return "lock.shield"
        case .shortcuts: return "command"
        }
    }

    var activeSymbol: String {
        switch self {
        case .launchpad: return "square.grid.3x3.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .capture: return "viewfinder"
        case .mouse: return "computermouse.fill"
        case .windowTiling: return "rectangle.split.2x1.fill"
        case .battery: return "battery.75"
        case .storage: return "internaldrive.fill"
        case .general: return "gearshape.fill"
        case .permissions: return "lock.shield.fill"
        case .shortcuts: return "command"
        }
    }

    var title: String {
        switch self {
        case .launchpad: return "启动台"
        case .clipboard: return "剪贴板"
        case .capture: return "截图"
        case .mouse: return "鼠标"
        case .windowTiling: return "窗口分屏"
        case .battery: return "电量监控"
        case .storage: return "空间管理"
        case .general: return "通用"
        case .permissions: return "系统权限"
        case .shortcuts: return "快捷键"
        }
    }

    var subtitle: String {
        switch self {
        case .launchpad: return "App 网格与 Dock"
        case .clipboard: return "历史、容量与粘贴"
        case .capture: return "区域截图、标注与路径粘贴"
        case .mouse: return "滚动、按键与手势"
        case .windowTiling: return "多窗组合分屏与整组还原"
        case .battery: return "蓝牙设备电量与提醒"
        case .storage: return "磁盘预警、清理与禁止更新"
        case .general: return "启动、外观、数据与诊断"
        case .permissions: return "辅助功能、录屏与通知"
        case .shortcuts: return "全局快捷键统一管理"
        }
    }

    var tint: Color {
        switch self {
        case .launchpad, .clipboard, .shortcuts: return BenchTheme.accent
        case .capture: return BenchTheme.capture
        case .mouse: return BenchTheme.mouse
        case .windowTiling: return BenchTheme.windowTiling
        case .battery: return BenchTheme.battery
        case .storage: return BenchTheme.storage
        case .general, .permissions: return BenchTheme.system
        }
    }
}

enum SettingsDirectoryGroup: CaseIterable, Identifiable {
    case tools, system

    var id: Self { self }

    var title: String { self == .tools ? "功能模块" : "系统设置" }

    var members: [SettingsSection] {
        SettingsSection.primarySections.filter { $0.directoryGroup == self }
    }
}

struct SettingsContentPolicy {
    let selectedSection: SettingsSection
    var navigationSections: [SettingsSection] { SettingsSection.primarySections }
    var sections: [SettingsSection] { [selectedSection.primarySection] }
    func isSelected(_ section: SettingsSection) -> Bool { section == selectedSection.primarySection }
}

enum SettingsFormMetrics {
    static let maxFormWidth: CGFloat = 640
    static let sidebarWidth: CGFloat = 216
}

/// Dual-zone grouped sidebar; only the selected section mounts in the detail pane.
@MainActor
struct SettingsWindowView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var permissions = PermissionCenter.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var contentPolicy: SettingsContentPolicy {
        SettingsContentPolicy(selectedSection: app.settingsSection)
    }

    private var shortVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "v\(short)"
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        if let build, !build.isEmpty {
            return "v\(short) (\(build))"
        }
        return "v\(short)"
    }

    private var missingPermissionCount: Int {
        PermissionKind.corePermissions
            .filter { permissions.state(for: $0) != .granted }
            .count
    }

    var body: some View {
        ZStack {
            BenchBackground()
            HStack(spacing: 0) {
                sidebar
                    .frame(
                        minWidth: SettingsFormMetrics.sidebarWidth,
                        idealWidth: SettingsFormMetrics.sidebarWidth,
                        maxWidth: SettingsFormMetrics.sidebarWidth
                    )
                    .layoutPriority(1)
                    .transaction { $0.animation = nil }
                Rectangle()
                    .fill(BenchTheme.stroke)
                    .frame(width: 1)
                ScrollView(.vertical) {
                    sectionContent(app.settingsSection.primarySection)
                        .frame(maxWidth: SettingsFormMetrics.maxFormWidth, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.top, 16)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(OverlayScrollViewConfigurator())
                }
                .id(app.settingsSection.primarySection)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: app.settingsSection)
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 13))
        .controlSize(.small)
        .toggleStyle(.checkbox)
        .foregroundStyle(BenchTheme.text)
        .frame(minWidth: 740, minHeight: 500)
        .overlay(alignment: .top) {
            ToastStack(toasts: app.toasts).padding(.top, 12)
        }
        .sheet(isPresented: $app.showOnboarding) {
            OnboardingView().environmentObject(app)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(BenchTheme.accent)
                    }
                }
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))

                HStack(spacing: 6) {
                    Text("Bench")
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(BenchTheme.text)
                    Text(shortVersion)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(BenchTheme.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(BenchTheme.controlTrack)
                        )
                        .lineLimit(1)
                        .fixedSize()
                        .help(appVersion)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 16) {
                ForEach(SettingsDirectoryGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(BenchTheme.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 3)

                        ForEach(group.members) { page in
                            sidebarRow(page)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(scheme == .dark ? BenchTheme.sidebarDark : BenchTheme.sidebarLight)
        .accessibilityLabel("设置目录")
    }

    private func sidebarRow(_ page: SettingsSection) -> some View {
        let idx = SettingsSection.primarySections.firstIndex(of: page) ?? 0
        let shortcutKey: KeyEquivalent? = if idx < 9 {
            KeyEquivalent(Character("\(idx + 1)"))
        } else if idx == 9 {
            KeyEquivalent("0")
        } else {
            nil
        }
        return SidebarNavRow(
            page: page,
            selected: contentPolicy.isSelected(page),
            shortcutKey: shortcutKey,
            badge: { sidebarBadge(for: page) },
            action: { app.selectSettingsSection(page) }
        )
    }

    @ViewBuilder
    private func sidebarBadge(for section: SettingsSection) -> some View {
        switch section {
        case .launchpad:
            SidebarStatusDot(active: app.launchpad.enabled)
        case .clipboard:
            SidebarStatusDot(active: app.clipboard.isEnabled)
        case .capture:
            SidebarStatusDot(active: app.capture.isEnabled)
        case .mouse:
            SidebarStatusDot(active: app.mouse.isEnabled)
        case .windowTiling:
            SidebarStatusDot(active: app.windowTiling.isEnabled)
        case .battery:
            SidebarStatusDot(active: app.battery.isEnabled)
        case .storage:
            let alerting = app.storage.alertEnabled &&
                (app.storage.snapshot.isLowDisk(thresholdGB: app.storage.lowFreeThresholdGB)
                 || app.storage.snapshot.isHighSwap(thresholdGB: app.storage.highSwapThresholdGB))
            SidebarStatusDot(
                active: app.storage.alertEnabled,
                activeColor: alerting ? BenchTheme.danger : BenchTheme.success,
                activeTooltip: alerting ? "磁盘空间或 Swap 触发预警" : "预警监控中",
                inactiveTooltip: "预警已关闭"
            )
        case .general:
            if LaunchAtLogin.status == .requiresApproval {
                SidebarStatusPill(text: "待批准", tint: BenchTheme.warning, filled: true)
            }
        case .permissions:
            if permissions.lastCheckedAt != nil && missingPermissionCount > 0 {
                Text("\(missingPermissionCount)")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(BenchTheme.accent)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(BenchTheme.accent.opacity(0.12)))
                    .overlay(Capsule().strokeBorder(BenchTheme.accent.opacity(0.24), lineWidth: 0.7))
                    .fixedSize()
            }
        case .shortcuts:
            EmptyView()
        }
    }

    @ViewBuilder
    private func sectionContent(_ section: SettingsSection) -> some View {
        switch section {
        case .launchpad:
            LaunchpadSettingsView(launchpad: app.launchpad)
        case .clipboard:
            ClipboardSettingsView(module: app.clipboard, onOpenShortcuts: {
                app.selectSettingsSection(.shortcuts)
            })
        case .capture:
            CaptureSettingsView(
                module: app.capture,
                onOpenPermissions: { app.selectSettingsSection(.permissions) },
                onOpenShortcuts: { app.selectSettingsSection(.shortcuts) }
            )
        case .mouse:
            MouseSettingsView(module: app.mouse)
        case .windowTiling:
            WindowTilingSettingsView(
                module: app.windowTiling,
                onOpenPermissions: {
                    app.selectSettingsSection(.permissions)
                },
                onOpenShortcuts: {
                    app.selectSettingsSection(.shortcuts)
                }
            )
        case .battery:
            BatterySettingsView(module: app.battery)
        case .storage:
            StorageSettingsView(module: app.storage)
        case .general:
            GeneralSettingsSection()
        case .permissions:
            BenchPermissionsPane(center: app.permissions)
        case .shortcuts:
            ShortcutsSettingsSection()
        }
    }
}

@MainActor
private struct SidebarNavRow<Badge: View>: View {
    let page: SettingsSection
    let selected: Bool
    let shortcutKey: KeyEquivalent?
    @ViewBuilder let badge: () -> Badge
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        rowButton
            .modifier(OptionalCommandShortcutModifier(key: shortcutKey))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.11), value: hovering)
            .accessibilityIdentifier("bench.settings.nav." + page.rawValue)
    }

    private var rowButton: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Capsule()
                    .fill(selected ? page.tint : Color.clear)
                    .frame(width: 3, height: 15)

                Image(systemName: selected ? page.activeSymbol : page.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? page.tint : (hovering ? BenchTheme.text : BenchTheme.secondary))
                    .frame(width: 18, height: 18)

                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? BenchTheme.text : (hovering ? BenchTheme.text : BenchTheme.secondary))
                    .lineLimit(1)

                Spacer(minLength: 4)
                badge()
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: 33, maxHeight: 33, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(
                        selected
                        ? (scheme == .dark ? Color.white.opacity(0.085) : Color.white)
                        : (hovering ? BenchTheme.sidebarHover : Color.clear)
                    )
            }
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

private struct OptionalCommandShortcutModifier: ViewModifier {
    let key: KeyEquivalent?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: .command)
        } else {
            content
        }
    }
}

private struct SidebarStatusDot: View {
    let active: Bool
    var activeColor: Color = BenchTheme.success
    var activeTooltip: String = "运行中"
    var inactiveTooltip: String = "已关闭"

    var body: some View {
        Circle()
            .fill(active ? activeColor : BenchTheme.tertiary.opacity(0.32))
            .frame(width: 6, height: 6)
            .help(active ? activeTooltip : inactiveTooltip)
            .accessibilityLabel(active ? activeTooltip : inactiveTooltip)
    }
}

/// Forces the enclosing NSScrollView to use macOS overlay scrollers even when an
/// external mouse or "Show scroll bars: Always" enables legacy scrollers, so tall
/// and short settings pages never shift horizontally by 15pt.
private struct OverlayScrollViewConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> OverlayScrollProbeView {
        OverlayScrollProbeView()
    }

    func updateNSView(_ nsView: OverlayScrollProbeView, context: Context) {
        nsView.applyOverlayStyle()
    }
}

private final class OverlayScrollProbeView: NSView {
    private var styleObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyOverlayStyle()
        if window != nil && styleObserver == nil {
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyOverlayStyle() }
            }
        }
    }

    override func layout() {
        super.layout()
        applyOverlayStyle()
    }

    deinit {
        if let styleObserver {
            NotificationCenter.default.removeObserver(styleObserver)
        }
    }

    func applyOverlayStyle() {
        var current: NSView? = self
        while let view = current {
            if let scrollView = view as? NSScrollView {
                if scrollView.scrollerStyle != .overlay {
                    scrollView.scrollerStyle = .overlay
                }
                if !scrollView.autohidesScrollers {
                    scrollView.autohidesScrollers = true
                }
                return
            }
            current = view.superview
        }
    }
}

private struct SidebarStatusPill: View {
    let text: String
    let tint: Color
    var filled: Bool = true

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: filled ? .semibold : .medium))
            .foregroundStyle(filled ? tint : BenchTheme.tertiary)
            .lineLimit(1)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(filled ? tint.opacity(0.12) : BenchTheme.controlTrack)
            )
            .overlay(
                Capsule().strokeBorder(filled ? tint.opacity(0.24) : BenchTheme.stroke, lineWidth: 0.7)
            )
            .fixedSize()
    }
}

// MARK: - Feature: Launchpad

@MainActor
private struct LaunchpadSettingsView: View {
    @ObservedObject var launchpad: LaunchpadController
    @State private var dockState: (benchTilePresent: Bool, systemLaunchpadHidden: Bool) = (false, false)
    @State private var dockFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "启动台",
                subtitle: "全屏应用网格、实时搜索与程序坞启动台入口。",
                icon: "square.grid.3x3",
                tint: BenchTheme.accent
            ) {
                Toggle(isOn: $launchpad.enabled) {
                    Text(launchpad.enabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用 Bench 启动台")
                .help("启用 Bench 启动台")
                .tint(BenchTheme.accent)
            }

            SettingsGroup(title: "应用网格概览") {
                SettingsRow(
                    title: "已索引 \(launchpad.apps.count) 个应用 · \(max(1, launchpad.pageCount)) 页",
                    subtitle: "打开后直接输入应用名即可快速搜索。"
                ) {
                    InfoPill(
                        text: dockState.benchTilePresent ? "程序坞已固定" : "未固定到程序坞",
                        icon: dockState.benchTilePresent ? "checkmark.circle.fill" : "circle.dashed",
                        tint: dockState.benchTilePresent ? BenchTheme.success : BenchTheme.tertiary
                    )
                } control: {
                    Button("打开启动台") {
                        launchpad.toggle()
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.accent, compact: true))
                    .disabled(!launchpad.enabled)
                }
            }

            SettingsGroup(title: "程序坞入口") {
                SettingsRow(
                    title: "在程序坞添加启动台图标",
                    subtitle: "在程序坞放置独立的启动台图标，点击即可打开。"
                ) {
                    Toggle("", isOn: Binding(
                        get: { dockState.benchTilePresent },
                        set: { visible in
                            switch DockLaunchpadManager.setBenchDockTileVisible(visible) {
                            case .success(let message):
                                dockFeedback = message
                            case .failure(let error):
                                dockFeedback = error.localizedDescription
                            }
                            dockState = DockLaunchpadManager.currentDockState()
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(!launchpad.enabled)
                    .accessibilityLabel("在程序坞添加启动台图标")
                    .help(launchpad.enabled ? "在程序坞放置启动台图标" : "需先启用 Bench 启动台")
                    .tint(BenchTheme.accent)
                }
                .opacity(launchpad.enabled ? 1 : 0.5)

                if DockIntegration.hasSystemLaunchpad {
                    SettingsDivider()

                    SettingsRow(
                        title: "隐藏系统自带启动台",
                        subtitle: "隐藏系统自带启动台图标，关闭后可随时恢复。"
                    ) {
                        Toggle("", isOn: Binding(
                            get: { dockState.systemLaunchpadHidden },
                            set: { hidden in
                                switch DockLaunchpadManager.setSystemLaunchpadHidden(hidden) {
                                case .success(let message):
                                    dockFeedback = message
                                case .failure(let error):
                                    dockFeedback = error.localizedDescription
                                }
                                dockState = DockLaunchpadManager.currentDockState()
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .accessibilityLabel("隐藏系统自带启动台")
                        .tint(BenchTheme.accent)
                    }
                }

                if let dockFeedback {
                    SettingsDivider()
                    Text(dockFeedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
            }
        }
        .onAppear {
            dockState = DockLaunchpadManager.currentDockState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            dockState = DockLaunchpadManager.currentDockState()
        }
    }
}

// MARK: - System: General & Startup

@MainActor
private struct GeneralSettingsSection: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var shortcuts = ShortcutCenter.shared
    @AppStorage("general.menuBarIcon") private var menuBarIcon = true
    @AppStorage("general.openMainWindowOnLaunch") private var openMainWindowOnLaunch = false
    @AppStorage("general.appearance") private var appearanceRaw = AppearanceMode.system.rawValue

    @State private var launchStatus = LaunchAtLogin.status
    @State private var launchError = false

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { AppearanceMode(rawValue: appearanceRaw) ?? .system },
            set: { mode in
                appearanceRaw = mode.rawValue
                mode.apply()
            }
        )
    }

    private var launchToggleBinding: Binding<Bool> {
        Binding(
            get: { launchStatus == .enabled || launchStatus == .requiresApproval },
            set: { enabled in
                let succeeded = LaunchAtLogin.set(enabled)
                launchStatus = LaunchAtLogin.status
                if succeeded {
                    Defaults.launchAtLogin = enabled
                } else {
                    launchError = true
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "通用",
                subtitle: "管理开机启动、界面外观、本地数据与诊断报告。",
                icon: "gearshape",
                tint: BenchTheme.system
            )

            SettingsGroup(title: "开机启动与驻留") {
                SettingsRow(
                    title: "登录时启动",
                    subtitle: launchSubtitle
                ) {
                    launchStatusPill
                } control: {
                    HStack(spacing: 10) {
                        if launchStatus == .requiresApproval || launchStatus == .unavailable {
                            Button("登录项设置…") {
                                LaunchAtLogin.openSystemSettings()
                            }
                            .buttonStyle(GhostButtonStyle(compact: true))
                        }
                        Toggle("", isOn: launchToggleBinding)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .accessibilityLabel("登录时启动")
                            .tint(BenchTheme.accent)
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: "启动时打开设置窗口",
                    subtitle: "关闭后，启动 Bench 时仅在菜单栏运行。"
                ) {
                    Toggle("", isOn: $openMainWindowOnLaunch)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.accent)
                }

                SettingsDivider()

                SettingsRow(
                    title: "在菜单栏显示图标",
                    subtitle: "关闭后仍可通过全局快捷键 \(shortcuts.combo(for: .summon).display) 随时打开设置。"
                ) {
                    Toggle("", isOn: Binding(
                        get: { menuBarIcon },
                        set: { value in
                            menuBarIcon = value
                            NotificationCenter.default.post(name: .benchMenuBarVisibilityChanged, object: value)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("显示菜单栏图标")
                    .tint(BenchTheme.accent)
                }
            }

            SettingsGroup(title: "外观") {
                SettingsRow(
                    title: "界面主题",
                    subtitle: "跟随系统，或固定使用浅色 / 深色外观。"
                ) {
                    BenchSegmentedControl(
                        options: AppearanceMode.allCases,
                        selection: appearanceBinding,
                        title: { $0.title },
                        accessibilityLabel: "界面主题",
                        tint: BenchTheme.accent
                    )
                    .frame(width: 222)
                }
            }

            SettingsGroup(title: "数据与诊断") {
                SettingsRow(
                    title: "本地数据目录",
                    subtitle: BenchPaths.support.path
                ) {
                    Button("在访达中显示") {
                        NSWorkspace.shared.open(BenchPaths.support)
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }

                SettingsDivider()

                SettingsRow(
                    title: "诊断信息",
                    subtitle: "导出运行状态报告用于排查问题，不包含剪贴板内容。"
                ) {
                    Button("导出诊断…") {
                        let url = app.exportDiagnostics()
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }

                SettingsDivider()

                SettingsRow(
                    title: "欢迎引导",
                    subtitle: "再次查看首次使用引导。"
                ) {
                    Button("重新查看引导") {
                        Defaults.hasCompletedOnboarding = false
                        app.showOnboarding = true
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchStatus = LaunchAtLogin.status
        }
        .alert("登录项未更改", isPresented: $launchError) {
            Button("打开登录项设置") { LaunchAtLogin.openSystemSettings() }
            Button("好", role: .cancel) {}
        } message: {
            Text("请在系统设置的「通用 → 登录项」中检查 Bench，再重试。")
        }
    }

    private var launchSubtitle: String {
        switch launchStatus {
        case .enabled:
            return "开机登录后自动启动 Bench。"
        case .requiresApproval:
            return "请在「系统设置 → 通用 → 登录项」中允许 Bench 运行。"
        case .disabled:
            return "开启后随系统登录自动启动。"
        case .unavailable:
            return "请先将 Bench 移入「应用程序」文件夹后再开启。"
        }
    }

    @ViewBuilder
    private var launchStatusPill: some View {
        switch launchStatus {
        case .enabled:
            InfoPill(text: launchStatus.label, icon: "checkmark.circle.fill", tint: BenchTheme.success)
        case .requiresApproval:
            InfoPill(text: launchStatus.label, icon: "exclamationmark.triangle.fill", tint: BenchTheme.warning)
        case .disabled:
            EmptyView()
        case .unavailable:
            InfoPill(text: launchStatus.label, icon: "info.circle", tint: BenchTheme.tertiary)
        }
    }
}

// MARK: - System: Shortcuts

@MainActor
private struct ShortcutsSettingsSection: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var shortcuts = ShortcutCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "快捷键",
                subtitle: "统一查看与修改 Bench 全部全局快捷键。",
                icon: "command",
                tint: BenchTheme.accent
            ) {
                Button("全部恢复默认") {
                    app.shortcuts.resetAll()
                    app.windowTiling.hotKeys.resetAll()
                    NotificationCenter.default.post(
                        name: .benchToast,
                        object: ToastMessage(text: "已恢复默认快捷键", icon: "keyboard")
                    )
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }

            SettingsGroup(title: "全局快捷键") {
                ForEach(Array(ShortcutAction.allCases.enumerated()), id: \.element.id) { index, action in
                    if index > 0 {
                        SettingsDivider()
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRow(
                            title: action.title,
                            subtitle: action.detail,
                            icon: action.icon,
                            tint: BenchTheme.accent
                        ) {
                            ShortcutRecorder(center: app.shortcuts, action: action)
                        }

                        if let err = shortcuts.registrationErrors[action] {
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 56)
                                .padding(.trailing, 16)
                                .padding(.bottom, 10)
                        }
                    }
                }

                WindowTilingShortcutRows(hotKeys: app.windowTiling.hotKeys)
            }
        }
    }
}

@MainActor
private struct WindowTilingShortcutRows: View {
    @ObservedObject var hotKeys: WindowTilingHotKeys

    var body: some View {
        ForEach(WindowTilingShortcutKind.allCases) { kind in
            SettingsDivider()
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(
                    title: kind.title,
                    subtitle: kind.subtitle,
                    icon: kind.icon,
                    tint: BenchTheme.windowTiling
                ) {
                    WindowTilingShortcutRecorder(hotKeys: hotKeys, kind: kind)
                }

                if let err = hotKeys.registrationErrors[kind] {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(BenchTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 56)
                        .padding(.trailing, 16)
                        .padding(.bottom, 10)
                }
            }
        }
    }
}
