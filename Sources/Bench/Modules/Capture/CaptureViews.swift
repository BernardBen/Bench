import SwiftUI
import AppKit

@MainActor
struct CaptureSettingsView: View {
    @ObservedObject var module: CaptureModule
    @ObservedObject private var permissions = PermissionCenter.shared
    @ObservedObject private var shortcuts = ShortcutCenter.shared

    var onOpenPermissions: () -> Void
    var onOpenShortcuts: () -> Void

    private var hasScreenPermission: Bool {
        permissions.state(for: .screenRecording) == .granted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "截图",
                subtitle: "轻量原生区域截图、圈记标注、放大镜吸色与终端图片路径自动粘贴。",
                icon: "viewfinder",
                tint: BenchTheme.capture
            ) {
                Toggle(isOn: $module.isEnabled) {
                    Text(module.isEnabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用截图模块")
                .tint(BenchTheme.capture)
            }

            if module.isEnabled && !hasScreenPermission {
                SettingsGroup(title: "需要屏幕录制权限") {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.dashed.badge.record")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(BenchTheme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("尚未授予「屏幕录制」权限")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            Text("点右侧按钮自动清理旧记录并打开系统设置，拖入列表即可完成授权。")
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.secondary)
                        }
                        Spacer()
                        Button("前往授权") {
                            permissions.request(.screenRecording)
                        }
                        .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }

            SettingsGroup(title: "快捷操作") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("区域截图快捷键")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(BenchTheme.text)
                        Text("当前快捷键 \(shortcuts.combo(for: .captureRegion).display)，冻结当前屏幕并框选标注。")
                            .font(.system(size: 11))
                            .foregroundStyle(BenchTheme.secondary)
                    }
                    Spacer()
                    Button("修改快捷键") { onOpenShortcuts() }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    Button("立即截图") { module.startRegionCapture() }
                        .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                        .disabled(!module.isEnabled)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            SettingsGroup(title: "选区与导出") {
                VStack(spacing: 0) {
                    toggleRow(
                        title: "智能选区自动吸附",
                        detail: "悬停自动识别窗口与控件边界，滚轮或 [ ] 切换层级，截图时按 U 可临时开关。",
                        isOn: $module.autoSnapEnabled
                    )
                    SettingsDivider()
                    toggleRow(
                        title: "终端粘贴自动转为 PNG 路径",
                        detail: "在 Terminal、iTerm2、Warp、Ghostty 等终端按 ⌘V 自动贴出临时文件路径供 Claude Code / Codex 直接读图；在聊天与文档中仍贴原图。",
                        isOn: $module.terminalPathPasteEnabled
                    )
                    SettingsDivider()
                    toggleRow(
                        title: "全局划词翻译（⌥T）",
                        detail: "默认关闭。开启后在任意应用选中文字按 ⌥T 弹出系统原生离线翻译（需辅助功能权限，关闭时零后台监听）。",
                        isOn: $module.selectionTranslateEnabled
                    )
                    SettingsDivider()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("默认保存目录")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            Text(module.resolvedSaveDirectoryURL.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(BenchTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("选择目录…") { module.chooseSaveDirectory() }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }

            SettingsGroup(title: "录屏设置") {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("默认录屏格式")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            Text("MP4 采用硬件 H.264 编码；GIF 采用 LZ4 磁盘流式暂存，长录不涨内存。")
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.secondary)
                        }
                        Spacer()
                        Picker("", selection: $module.recordingFormat) {
                            ForEach(CaptureRecordingFormat.allCases) { fmt in
                                Text(fmt.title).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 116)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    SettingsDivider()
                    toggleRow(
                        title: "录屏内录系统声音（仅 MP4）",
                        detail: module.recordingFormat == .gif
                            ? "GIF 格式不支持音频轨；切换为 MP4 后生效。"
                            : "通过 ScreenCaptureKit 直接采集电脑内部音频，无需虚拟声卡。",
                        isOn: $module.recordingSystemAudio
                    )
                    .disabled(module.recordingFormat == .gif)
                    .opacity(module.recordingFormat == .gif ? 0.55 : 1.0)
                    SettingsDivider()
                    toggleRow(
                        title: "显示鼠标点击波纹",
                        detail: "录制时在点击位置显示轻量波纹提示。",
                        isOn: $module.recordingClickRipple
                    )
                }
            }

            SettingsGroup(title: "截图内常用按键") {
                VStack(alignment: .leading, spacing: 6) {
                    keyRow("单击 / 拖拽", "锁定吸附选区或自由框选（⌘A 全屏选区）")
                    keyRow("S / L / V", "顶部切换「截图 / 长截图 / 录屏」模式")
                    keyRow("1 – 8", "快速切换矩形/直线/聚光灯、椭圆、箭头、画笔、序号、文字、标签、打码")
                    keyRow("滚轮 / [ ]", "在控件、窗口与全屏之间切换吸附层级")
                    keyRow("C / ⇧C", "吸色模式下复制 HEX 或 RGB 色值")
                    keyRow("U / Space", "临时开关吸附 / 按住空格拖拽移动选区")
                    keyRow("M / T / Y / P", "一键隐私打码 / 离线识字 / 离线翻译 / 固定贴图")
                    keyRow("↩ / 双击 / ⌘S", "复制到剪贴板或保存到默认目录（⌫ 删除选中标注）")
                    keyRow("右键 / Esc", "重选区域或取消退出")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    private func toggleRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(BenchTheme.text)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(BenchTheme.capture)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func keyRow(_ key: String, _ desc: String) -> some View {
        HStack(spacing: 10) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(BenchTheme.text)
                .frame(width: 112, alignment: .leading)
            Text(desc)
                .font(.system(size: 11.5))
                .foregroundStyle(BenchTheme.secondary)
            Spacer()
        }
    }
}
