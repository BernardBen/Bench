import SwiftUI
import AppKit

@MainActor
struct StorageSettingsView: View {
    @ObservedObject var module: StorageModule
    @State private var confirmCleanSheet = false
    @State private var showSwapReleaseSheet = false

    private enum LowFreeOption: Int, CaseIterable, Identifiable {
        case gb10 = 10
        case gb15 = 15
        case gb20 = 20
        case gb30 = 30
        case gb50 = 50
        case gb80 = 80

        var id: Int { rawValue }
        var label: String { "\(rawValue) GB" }
    }

    private enum HighSwapOption: Int, CaseIterable, Identifiable {
        case gb4 = 4
        case gb6 = 6
        case gb8 = 8
        case gb12 = 12
        case gb16 = 16
        case gb24 = 24

        var id: Int { rawValue }
        var label: String { "\(rawValue) GB" }
    }

    private var lowFreeBinding: Binding<LowFreeOption> {
        Binding(
            get: { LowFreeOption(rawValue: module.lowFreeThresholdGB) ?? .gb15 },
            set: { module.lowFreeThresholdGB = $0.rawValue }
        )
    }

    private var highSwapBinding: Binding<HighSwapOption> {
        Binding(
            get: { HighSwapOption(rawValue: module.highSwapThresholdGB) ?? .gb8 },
            set: { module.highSwapThresholdGB = $0.rawValue }
        )
    }

    private var diskTint: Color {
        if module.snapshot.isLowDisk(thresholdGB: module.lowFreeThresholdGB) {
            return BenchTheme.danger
        }
        if module.snapshot.availableGB < Double(module.lowFreeThresholdGB) + 10 {
            return BenchTheme.warning
        }
        return BenchTheme.storage
    }

    private var swapTint: Color {
        if module.snapshot.isHighSwap(thresholdGB: module.highSwapThresholdGB) {
            return BenchTheme.danger
        }
        if module.snapshot.swapUsedGB >= Double(module.highSwapThresholdGB) * 0.75 {
            return BenchTheme.warning
        }
        return BenchTheme.storage
    }

    private var scanStatusText: String {
        if module.isCleaning { return "正在清理…" }
        if module.isScanning { return "正在扫描…" }
        if let date = module.lastScannedAt {
            return "扫描于 \(date.formatted(date: .omitted, time: .shortened))"
        }
        return "点击扫描检查冗余"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "空间管理",
                subtitle: "监控磁盘可用空间与 Swap 压力，精准清理安装与构建残留，按需禁止软件后台静默更新。",
                icon: "internaldrive",
                tint: BenchTheme.storage
            )

            // MARK: 1. Disk & Swap Telemetry + User-configurable Alerts
            SettingsGroup(title: "磁盘与 Swap 监控") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("系统盘可用空间")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            Text("总容量 \(StorageFormat.bytes(module.snapshot.totalBytes)) · 已用 \(StorageFormat.bytes(module.snapshot.usedBytes))")
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.tertiary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Text(StorageFormat.bytes(module.snapshot.availableBytes))
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(diskTint)
                            Button("刷新") {
                                module.refreshTelemetry()
                            }
                            .buttonStyle(GhostButtonStyle(compact: true))
                        }
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(BenchTheme.controlTrack)
                            Capsule()
                                .fill(diskTint)
                                .frame(width: max(6, geo.size.width * module.snapshot.usedFraction))
                        }
                    }
                    .frame(height: 6)

                    HStack(spacing: 8) {
                        Label {
                            Text("当前 Swap 占用 \(StorageFormat.bytes(module.snapshot.swapUsedBytes))")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(swapTint)
                        } icon: {
                            Image(systemName: "memorychip")
                                .font(.system(size: 11.5))
                                .foregroundStyle(swapTint)
                        }

                        swapStatusBadge

                        Spacer()

                        Button("释放") {
                            showSwapReleaseSheet = true
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .help("查看高内存占用 Top 5 应用并按需退出释放 Swap")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                SettingsDivider()

                SettingsRow(
                    title: "低空间与高 Swap 提醒",
                    subtitle: "达到下方自定义阈值时发送系统通知（需开启通知权限）。"
                ) {
                    Toggle("", isOn: $module.alertEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.storage)
                }

                SettingsDivider()

                SettingsRow(
                    title: "可用空间低于",
                    subtitle: "按本机硬盘容量自由设定，例如 256GB 建议 15–20 GB。"
                ) {
                    BenchMenuPicker(
                        options: LowFreeOption.allCases,
                        selection: lowFreeBinding,
                        title: \.label,
                        accessibilityLabel: "可用空间预警阈值",
                        tint: BenchTheme.storage,
                        width: 116
                    )
                    .disabled(!module.alertEnabled)
                    .opacity(module.alertEnabled ? 1 : 0.5)
                }

                SettingsDivider()

                SettingsRow(
                    title: "Swap 占用高于",
                    subtitle: "长时间不重启且内存紧张时 Swap 会持续占用系统盘空间。"
                ) {
                    BenchMenuPicker(
                        options: HighSwapOption.allCases,
                        selection: highSwapBinding,
                        title: \.label,
                        accessibilityLabel: "Swap 占用预警阈值",
                        tint: BenchTheme.storage,
                        width: 116
                    )
                    .disabled(!module.alertEnabled)
                    .opacity(module.alertEnabled ? 1 : 0.5)
                }
            }

            // MARK: 2. Targeted Cleanup (No dev package cache churn)
            SettingsGroup(title: "冗余清理", trailing: scanStatusText) {
                HStack(spacing: 10) {
                    Text("默认跳过 Homebrew / pip / npm / Gradle 等常用开发缓存，清理项先移入废纸篓可反悔。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(module.isScanning ? "扫描中…" : "立即扫描") {
                        module.scanCleanableItems()
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(module.isScanning || module.isCleaning)

                    if !module.selectedCleanItems.isEmpty {
                        Button("清理所选 (\(StorageFormat.bytes(module.selectedCleanTotalBytes)))") {
                            confirmCleanSheet = true
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                        .disabled(module.isScanning || module.isCleaning)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                SettingsDivider()

                // Project build directories selector
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("项目构建目录扫描")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            Text("添加代码根目录后，自动检测 Rust target / Swift .build 产物（仅清产物，保留源码）。")
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("添加目录…") {
                            pickProjectDirectory()
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    }

                    if !module.projectRoots.isEmpty {
                        FlowProjectRootsView(roots: module.projectRoots) { removed in
                            module.removeProjectRoot(removed)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)

                if module.cleanItems.isEmpty && module.lastScannedAt != nil && !module.isScanning {
                    SettingsDivider()
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(BenchTheme.success)
                        Text("未发现超过阈值的大型安装器、重复旧安装包或构建产物残留。")
                            .font(.system(size: 12))
                            .foregroundStyle(BenchTheme.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }

                if !module.priorityItems.isEmpty {
                    SettingsDivider()
                    cleanSectionLabel("优先清理（安装器残留、历史多版本包、临时库与构建产物）")
                    ForEach(Array(module.priorityItems.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { SettingsDivider() }
                        StorageCleanItemRow(
                            item: item,
                            isSelected: module.selectedCleanIDs.contains(item.id),
                            onToggle: { module.toggleCleanSelection(item.id) }
                        )
                    }
                }

                if !module.reviewItems.isEmpty {
                    SettingsDivider()
                    cleanSectionLabel("按需复核（单应用大体积缓存，默认不勾选，建议先退出对应应用）")
                    ForEach(Array(module.reviewItems.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { SettingsDivider() }
                        StorageCleanItemRow(
                            item: item,
                            isSelected: module.selectedCleanIDs.contains(item.id),
                            onToggle: { module.toggleCleanSelection(item.id) }
                        )
                    }
                }
            }

            // MARK: 3. Per-App Silent Update Blocker
            SettingsGroup(title: "禁止静默更新", trailing: "已检测 \(module.updateTargets.count) 项") {
                HStack(spacing: 10) {
                    Text("通过官方偏好项关闭后台自动更新，不破坏应用签名。遇到“不更新不让用”的强制弹窗时，临时关闭开关即可正常升级。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("刷新列表") {
                        module.refreshUpdateTargets()
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)

                if module.updateTargets.isEmpty {
                    SettingsDivider()
                    Text("暂未在 /Applications 中检测到可托管的自动更新组件（Edge / Chrome / Sparkle 应用）。")
                        .font(.system(size: 12))
                        .foregroundStyle(BenchTheme.tertiary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                } else {
                    ForEach(module.updateTargets) { target in
                        SettingsDivider()
                        UpdateBlockRow(target: target) { blocked in
                            module.setUpdateBlocked(blocked, for: target.id)
                        }
                    }
                }
            }
        }
        .onAppear {
            module.refresh()
            if module.lastScannedAt == nil && !module.isScanning {
                module.scanCleanableItems()
            }
        }
        .alert("确认移至废纸篓？", isPresented: $confirmCleanSheet) {
            Button("取消", role: .cancel) {}
            Button("移至废纸篓", role: .destructive) {
                module.cleanSelectedItems()
            }
        } message: {
            Text("将把所选的 \(module.selectedCleanItems.count) 项（约 \(StorageFormat.bytes(module.selectedCleanTotalBytes))）移至废纸篓，确认无误后再清空废纸篓即可彻底释放空间。")
        }
        .sheet(isPresented: $showSwapReleaseSheet) {
            SwapReleaseSheet(module: module)
        }
    }

    @ViewBuilder
    private var swapStatusBadge: some View {
        let isLowDisk = module.snapshot.isLowDisk(thresholdGB: module.lowFreeThresholdGB)
        let isHighSwap = module.snapshot.isHighSwap(thresholdGB: module.highSwapThresholdGB)
        let label = isLowDisk ? "可用空间偏低" : (isHighSwap ? "Swap 偏高" : "状态正常")
        let fg: Color = (isLowDisk || isHighSwap) ? BenchTheme.danger : BenchTheme.success
        let bg: Color = (isLowDisk || isHighSwap) ? BenchTheme.danger.opacity(0.11) : BenchTheme.success.opacity(0.11)

        Text(label)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(bg))
    }

    private func cleanSectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(BenchTheme.tertiary)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func pickProjectDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "添加目录"
        panel.message = "选择包含 Rust 或 Swift 项目的文件夹，Bench 只会扫描其中的构建产物目录。"
        if panel.runModal() == .OK, let url = panel.url {
            module.addProjectRoot(url.path)
        }
    }
}

private struct StorageCleanItemRow: View {
    let item: StorageCleanItem
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? BenchTheme.storage : BenchTheme.tertiary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(BenchTheme.text)
                Text(item.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Text(StorageFormat.bytes(item.sizeBytes))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(BenchTheme.text)

            if let primary = item.primaryPath {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([primary])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(BenchTheme.secondary)
                }
                .buttonStyle(.plain)
                .help("在访达中显示")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

private struct UpdateBlockRow: View {
    let target: UpdateBlockTarget
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let path = target.appPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(BenchTheme.storage)
                    .frame(width: 24, height: 24)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(target.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                    Text(target.mechanism.badge)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(BenchTheme.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(BenchTheme.controlTrack, in: Capsule())
                }
                Text(target.note)
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Text(target.isBlocked ? "已禁止" : "未禁止")
                .font(.system(size: 11))
                .foregroundStyle(target.isBlocked ? BenchTheme.storage : BenchTheme.tertiary)

            Toggle("", isOn: Binding(
                get: { target.isBlocked },
                set: { onToggle($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .tint(BenchTheme.storage)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct FlowProjectRootsView: View {
    let roots: [String]
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(roots, id: \.self) { root in
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(BenchTheme.storage)
                    Text(root)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(BenchTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        onRemove(root)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(BenchTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("移除目录")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(BenchTheme.controlTrack, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

@MainActor
private struct SwapReleaseSheet: View {
    @ObservedObject var module: StorageModule
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [SwapProcessEntry] = []
    @State private var quittingPIDs: Set<pid_t> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("释放 Swap 空间")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(BenchTheme.text)
                    Text("当前 Swap 占用 \(StorageFormat.bytes(module.snapshot.swapUsedBytes)) · 已过滤系统进程")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(BenchTheme.secondary)
                }
                Spacer()
                Button("刷新") {
                    reload()
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }

            Text("macOS 的 Swap 由系统内核自动回收，无法直接强制清空；按需退出以下内存占用最高的应用后，系统会逐步释放对应的 Swap。")
                .font(.system(size: 11.5))
                .foregroundStyle(BenchTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                if entries.isEmpty {
                    HStack {
                        Spacer()
                        Text("当前没有可退出的高占用应用")
                            .font(.system(size: 12))
                            .foregroundStyle(BenchTheme.tertiary)
                            .padding(.vertical, 26)
                        Spacer()
                    }
                } else {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                        if idx > 0 {
                            SettingsDivider()
                        }
                        HStack(spacing: 10) {
                            Image(nsImage: appIcon(for: entry))
                                .resizable()
                                .frame(width: 24, height: 24)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(BenchTheme.text)
                                    .lineLimit(1)
                                if entry.processCount > 1 {
                                    Text("含 \(entry.processCount) 个进程")
                                        .font(.system(size: 10))
                                        .foregroundStyle(BenchTheme.tertiary)
                                }
                            }

                            Spacer(minLength: 8)

                            Text(StorageFormat.bytes(entry.memoryBytes))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BenchTheme.warning)

                            Button(quittingPIDs.contains(entry.pid) ? "退出中…" : "退出") {
                                terminateApp(entry)
                            }
                            .buttonStyle(GhostButtonStyle(tint: BenchTheme.danger, compact: true))
                            .disabled(quittingPIDs.contains(entry.pid))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
            }
            .background(BenchTheme.panelLight.opacity(0.001))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(BenchTheme.controlTrack.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
            )

            HStack {
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.storage, compact: true))
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 448)
        .onAppear {
            reload()
        }
    }

    private func reload() {
        module.refreshTelemetry()
        entries = SwapProcessInspector.topUserApps(limit: 5)
        let alive = Set(entries.map(\.pid))
        quittingPIDs = quittingPIDs.intersection(alive)
    }

    private func terminateApp(_ entry: SwapProcessEntry) {
        guard let app = NSRunningApplication(processIdentifier: entry.pid) else {
            reload()
            return
        }
        quittingPIDs.insert(entry.pid)
        _ = app.terminate()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            reload()
        }
    }

    private func appIcon(for entry: SwapProcessEntry) -> NSImage {
        if let app = NSRunningApplication(processIdentifier: entry.pid), let icon = app.icon {
            return icon
        }
        if let path = entry.bundlePath {
            return NSWorkspace.shared.icon(forFile: path)
        }
        return NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
    }
}
