import SwiftUI
import AppKit

// MARK: - Floating panel

struct ClipboardPanelView: View {
    @ObservedObject var model: ClipboardPanelModel
    @ObservedObject var store: ClipboardStore

    var onPaste: (ClipItem, Bool) -> Void
    var onCopy: (ClipItem) -> Void
    var onTogglePin: (UUID) -> Void
    var onDelete: (UUID) -> Void
    var onClose: () -> Void
    var onPreviewImage: (ClipItem) -> Void = { _ in }
    var onPinToDesktop: (ClipItem) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @FocusState private var searchFocused: Bool
    @State private var hovered: UUID?
    @State private var hoveringClose = false
    @State private var hoveringClear = false
    @State private var optionPressed = false
    @State private var optionMonitor: Any?

    private var cardSurface: Color {
        scheme == .dark ? Color(hex: 0x171E28) : BenchTheme.panelLight
    }

    var body: some View {
        let snapshot = model.snapshot
        let selectedItem = snapshot.selectedItem(for: model.selection)
        VStack(spacing: 0) {
            topBar
            filterBar
            HStack(spacing: 10) {
                list(snapshot)
                    .frame(width: 324)
                    .background(cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
                    )
                    .shadow(color: scheme == .dark ? .clear : Color.black.opacity(0.035), radius: 3, y: 1)

                preview(selectedItem)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
                    )
                    .shadow(color: scheme == .dark ? .clear : Color.black.opacity(0.035), radius: 3, y: 1)
            }
            .padding(.horizontal, 12)
            footer(selectedItem: selectedItem)
        }
        .frame(width: 840, height: 572)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.12) : BenchTheme.strokeStrong, lineWidth: 1)
        )
        // NSPanel supplies the window shadow. A second shadow here would
        // rasterize the entire panel, including the changing list/preview.
        .onAppear {
            searchFocused = false
            model.resetSelection()
        }
        .benchOnChange(of: model.focusTicket) { _ in
            searchFocused = true
        }
        .benchOnChange(of: model.blurTicket) { _ in
            searchFocused = false
        }
        .benchOnChange(of: snapshot.key) { _ in
            // Also reconcile captures, external clears, eviction and changes to favorites.
            // Keep a still-visible UUID selected even if its row moved.
            model.resetSelection()
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(cardSurface)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(searchFocused ? BenchTheme.clipboard : BenchTheme.tertiary)
                TextField("搜索剪贴板…", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(BenchTheme.text)
                    .focused($searchFocused)
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(BenchTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                } else if !searchFocused {
                    Text("⌘F")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(BenchTheme.tertiary.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(scheme == .dark ? Color.white.opacity(0.06) : BenchTheme.controlTrack)
                        )
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 288, height: 29)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        searchFocused || !model.query.isEmpty
                        ? cardSurface
                        : (scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.62))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        searchFocused
                        ? BenchTheme.clipboard.opacity(0.5)
                        : BenchTheme.stroke.opacity(scheme == .dark ? 0.8 : 0.75),
                        lineWidth: 0.8
                    )
            )

            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .benchWindowDraggable()
                .help("拖动此处移动面板")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hoveringClose ? BenchTheme.text : BenchTheme.tertiary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(hoveringClose ? BenchTheme.controlTrack : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .help("关闭 (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 8)
        .frame(height: 48)
    }

    @ViewBuilder
    private var panelBackground: some View {
        if scheme == .dark {
            Color(hex: 0x0E131A)
        } else {
            Color(hex: 0xEEF2F7)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(ClipFilter.Kind.allCases, id: \.self) { kind in
                Button {
                    model.filter = kind
                } label: {
                    Text(kind.rawValue)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.filter == kind ? BenchTheme.onAccent : BenchTheme.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(
                                model.filter == kind
                                ? BenchTheme.clipboard
                                : (scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.72))
                            )
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 8)
            Text("\(store.items.count) 条")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(BenchTheme.tertiary)
                .fixedSize()
            if !store.items.isEmpty {
                Button {
                    store.clearAll(keepingPinned: !optionPressed)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                        Text(optionPressed ? "全部清空" : "清空")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(
                        optionPressed || hoveringClear
                        ? BenchTheme.danger
                        : BenchTheme.secondary
                    )
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                optionPressed || hoveringClear
                                ? BenchTheme.danger.opacity(0.12)
                                : (scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.75))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                optionPressed || hoveringClear
                                ? BenchTheme.danger.opacity(0.28)
                                : BenchTheme.stroke,
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .onHover { hoveringClear = $0 }
                .help(optionPressed ? "清空全部历史（含已收藏）" : "清空未收藏历史（按住 ⌥ 全部清空）")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func list(_ snapshot: ClipboardPanelSnapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(snapshot.items) { item in
                        row(item, quickPasteNumber: snapshot.quickPasteNumber(for: item.id))
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .benchOnChange(of: model.scrollTicket) { _ in
                guard let selection = model.selection else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(selection)
                }
            }
        }
        .overlay {
            if snapshot.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: model.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(BenchTheme.tertiary.opacity(0.6))
                    Text(model.query.isEmpty ? "复制点什么试试" : "没有匹配的记录")
                        .font(.system(size: 12))
                        .foregroundStyle(BenchTheme.tertiary)
                }
            }
        }
    }

    private func row(_ item: ClipItem, quickPasteNumber: Int?) -> some View {
        let selected = model.selection == item.id
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(item.kind.tint.opacity(0.14))
                ClipboardPanelThumbnail(item: item, store: store)
            }
            .frame(width: 32, height: 32)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(item.kind.tint.opacity(0.18), lineWidth: 0.6)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(ClipboardPanelText.title(for: item))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(BenchTheme.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.kind.title)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(item.kind.tint.opacity(0.9))
                    if let source = item.sourceName, Defaults.clipboardShowSourceApp {
                        Text("·").foregroundStyle(BenchTheme.tertiary.opacity(0.55))
                        Text(source)
                            .font(.system(size: 9.5))
                            .foregroundStyle(BenchTheme.secondary)
                            .lineLimit(1)
                    }
                    Text("·").foregroundStyle(BenchTheme.tertiary.opacity(0.55))
                    Text(Fmt.ago(item.createdAt))
                        .font(.system(size: 9.5))
                        .foregroundStyle(BenchTheme.secondary)
                }
            }
            Spacer(minLength: 4)
            if let quickPasteNumber {
                KeyCap(text: "\(quickPasteNumber)")
                    .help("按 \(quickPasteNumber) 快速粘贴第 \(quickPasteNumber) 条记录")
            }
            if item.pinned {
                Image(systemName: "star.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(BenchTheme.accent.opacity(0.85))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? BenchTheme.clipboard.opacity(scheme == .dark ? 0.16 : 0.11) : (hovered == item.id ? BenchTheme.rowHover : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? BenchTheme.clipboard.opacity(0.28) : .clear, lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                guard model.shouldAcceptHover() else { return }
                if hovered != item.id { hovered = item.id }
                if model.selection != item.id { model.selection = item.id }
            } else if hovered == item.id {
                hovered = nil
            }
        }
        .onTapGesture {
            model.selection = item.id
            onPaste(item, false)
        }
        .clipHistoryDrag(item: item, store: store)
        .contextMenu {
            Button("粘贴") { onPaste(item, false) }
            if let plainTitle = item.plainTextMenuTitle {
                Button(plainTitle) { onPaste(item, true) }
            }
            if item.kind == .image {
                Button("放大预览") { onPreviewImage(item) }
                Button("固定到桌面贴图") { onPinToDesktop(item) }
            }
            Divider()
            Button("复制到剪贴板") { onCopy(item) }
            Button(item.pinned ? "取消收藏" : "收藏") { onTogglePin(item.id) }
            Divider()
            Button("删除", role: .destructive) {
                onDelete(item.id)
            }
        }
    }

    private func preview(_ selectedItem: ClipItem?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = selectedItem {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: item.kind.icon)
                            .font(.system(size: 10, weight: .semibold))
                        Text(item.kind.title)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(item.kind.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(item.kind.tint.opacity(0.12)))
                    .fixedSize()

                    if item.kind == .image, let sizeText = item.imageSize, !sizeText.isEmpty {
                        Text(sizeText)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(BenchTheme.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    } else {
                        Text(Fmt.ago(item.createdAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(BenchTheme.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    Spacer(minLength: 4)

                    Button {
                        onTogglePin(item.id)
                    } label: {
                        Image(systemName: item.pinned ? "star.fill" : "star")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(item.pinned ? BenchTheme.accent : BenchTheme.secondary)
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(item.pinned ? BenchTheme.accentSoft : BenchTheme.controlTrack.opacity(0.55))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(item.pinned ? "取消收藏 (⌘P)" : "收藏 (⌘P)")

                    if item.kind == .image {
                        Button {
                            onPinToDesktop(item)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "pin")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("贴图")
                            }
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .help("固定为桌面悬浮贴图")
                    }

                    if let plainTitle = item.plainTextActionTitle {
                        Button(plainTitle) { onPaste(item, true) }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }

                    Button("粘贴") { onPaste(item, false) }
                        .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.clipboard, compact: true))
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .buttonStyle(.plain)

                previewBody(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            } else {
                EmptyHint(icon: "eye", title: "选择一条记录预览")
            }
        }
    }

    @ViewBuilder
    private func previewBody(_ item: ClipItem) -> some View {
        switch item.kind {
        case .image:
            if let image = store.image(for: item) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(BenchTheme.controlTrack.opacity(scheme == .dark ? 0.55 : 0.42))
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                onPreviewImage(item)
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(width: 24, height: 24)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                            .fill(Color.black.opacity(0.56))
                                    )
                            }
                            .buttonStyle(.plain)
                            .padding(6)
                            .help("放大预览 (Space)")
                        }
                        .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(BenchTheme.stroke, lineWidth: 0.8)
                )
                .contentShape(Rectangle())
                .onTapGesture { onPreviewImage(item) }
                .clipHistoryDrag(item: item, store: store)
                .help("点击或按空格查看大图；按住可直接拖出为 PNG 文件")
            } else {
                EmptyHint(icon: "photo", title: "图片文件缺失")
            }
        case .files:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(item.files, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                .resizable()
                                .frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(BenchTheme.text)
                                    .lineLimit(1)
                                Text((path as NSString).deletingLastPathComponent)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(BenchTheme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                }
            }
        case .text, .rich:
            ClipboardPanelTextPreview(text: item.text)
                .id(item.id) // Expansion/scroll position belongs to this clip alone.
        }
    }

    private func footer(selectedItem: ClipItem?) -> some View {
        HStack(spacing: 11) {
            HStack(spacing: 4) {
                KeyCap(text: "↑↓")
                Text("选择").font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
            }
            HStack(spacing: 4) {
                KeyCap(text: "↩")
                Text("粘贴").font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
            }
            if let plainTitle = selectedItem?.plainTextActionTitle {
                HStack(spacing: 4) {
                    KeyCap(text: "⇧↩")
                    Text(plainTitle).font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
                }
            }
            HStack(spacing: 4) {
                KeyCap(text: "⌫")
                Text("删除").font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
            }
            if selectedItem?.kind == .image {
                HStack(spacing: 4) {
                    KeyCap(text: "Space")
                    Text("放大").font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
                }
            }
            HStack(spacing: 4) {
                KeyCap(text: "⌘P")
                Text("收藏").font(.system(size: 9.5)).foregroundStyle(BenchTheme.tertiary)
            }
            Spacer()
            if AXIsProcessTrusted() {
                Label("可直接粘贴", systemImage: "checkmark.seal")
                    .font(.system(size: 9.5))
                    .foregroundStyle(BenchTheme.tertiary)
            } else {
                Label("授权辅助功能后可自动粘贴", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9.5))
                    .foregroundStyle(BenchTheme.accent.opacity(0.85))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .onAppear {
            optionPressed = NSEvent.modifierFlags.contains(.option)
            if let existing = optionMonitor {
                NSEvent.removeMonitor(existing)
                optionMonitor = nil
            }
            optionMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                optionPressed = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear {
            if let optionMonitor {
                NSEvent.removeMonitor(optionMonitor)
                self.optionMonitor = nil
            }
            optionPressed = false
        }
    }
}

// A lazy row resolves only its own thumbnail. No eager image reads while building
// a result snapshot, and hover/selection are not inputs to this view's body.
private struct ClipboardPanelThumbnail: View {
    let item: ClipItem
    let store: ClipboardStore

    var body: some View {
        if item.kind == .image, let image = store.image(for: item) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            Image(systemName: item.kind.icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(item.kind.tint)
        }
    }
}

private struct ClipboardPanelTextPreview: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false

    var body: some View {
        let preview = ClipboardPanelText.preview(text)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(expanded ? text : preview.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BenchTheme.text.opacity(0.88))
                    .textSelection(.enabled)
                if preview.isTruncated && !expanded {
                    Button("查看全文") { expanded = true }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.035) : BenchTheme.controlTrack.opacity(0.55))
            )
        }
    }
}

// MARK: - Settings

struct ClipboardSettingsView: View {
    @ObservedObject var module: ClipboardModule
    @ObservedObject var store: ClipboardStore
    @ObservedObject private var permissions = PermissionCenter.shared
    @ObservedObject private var shortcuts = ShortcutCenter.shared
    var onOpenShortcuts: (() -> Void)? = nil

    @AppStorage("clipboard.plainDefault") private var plainDefault = false
    @AppStorage("clipboard.sourceApp") private var showSourceApp = true

    @State private var ignoreApps = Defaults.clipboardIgnoreApps
    @State private var confirmClear = false
    @State private var showCapacityConfirmation = false
    @State private var pendingLimit: Int?
    @State private var pendingRemovalCount = 0
    @State private var capacityFeedback: String?
    @State private var ignoreAppFeedback: String?

    init(module: ClipboardModule, onOpenShortcuts: (() -> Void)? = nil) {
        self.module = module
        self.store = module.store
        self.onOpenShortcuts = onOpenShortcuts
    }

    private var panelSubtitle: String {
        if permissions.state(for: .accessibility) != .granted {
            return "自动粘贴需开启辅助功能权限。"
        }
        return "按 1–5 快速粘贴前 5 条记录。"
    }

    var body: some View {
        let storage = ByteCountFormatter.string(fromByteCount: Int64(store.storageBytes), countStyle: .file)
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionHeader(
                title: "剪贴板",
                subtitle: "自动记录文本、图片与文件，支持搜索、收藏与纯文本粘贴。",
                icon: "doc.on.clipboard",
                tint: BenchTheme.clipboard
            ) {
                Toggle(isOn: $module.isEnabled) {
                    Text(module.isEnabled ? "已启用" : "未启用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("启用剪贴板历史")
                .tint(BenchTheme.clipboard)
            }

            SettingsGroup(title: "历史面板与容量") {
                SettingsRow(
                    title: "历史面板",
                    subtitle: panelSubtitle
                ) {
                    HStack(spacing: 8) {
                        ShortcutBadgeLink(
                            text: shortcuts.combo(for: .clipboard).display,
                            tint: BenchTheme.clipboard,
                            action: onOpenShortcuts
                        )
                        Button("查看历史面板") { module.openPanelFromMain() }
                            .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.clipboard, compact: true))
                    }
                }

                SettingsDivider()

                HStack(spacing: 12) {
                    Text("已存 \(store.items.count) / \(store.historyLimit) 条")
                    Text("·")
                        .foregroundStyle(BenchTheme.tertiary)
                    Text("收藏 \(store.pinnedCount) 条")
                    Spacer()
                    Text("占用 \(storage)")
                }
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(BenchTheme.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            SettingsGroup(title: "粘贴与显示") {
                SettingsRow(
                    title: "默认粘贴为纯文本",
                    subtitle: "粘贴富文本时自动去除格式，仅保留纯文本。"
                ) {
                    Toggle("", isOn: $plainDefault)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.clipboard)
                }

                SettingsDivider()

                SettingsRow(
                    title: "显示记录来源",
                    subtitle: "在历史列表中显示复制来源应用。"
                ) {
                    Toggle("", isOn: $showSourceApp)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .tint(BenchTheme.clipboard)
                }
            }

            SettingsGroup(title: "容量与清理") {
                SettingsRow(
                    title: "保留条数",
                    subtitle: "超出上限时自动清理最早的未收藏记录。"
                ) {
                    let limits = Array(Set(ClipboardCapacity.presets + [store.historyLimit])).sorted()
                    BenchMenuPicker(
                        options: limits,
                        selection: Binding(get: { store.historyLimit }, set: { changeLimit($0) }),
                        title: { $0 == ClipboardCapacity.defaultLimit ? "\($0) 条（默认）" : "\($0) 条" },
                        accessibilityLabel: "历史保留条数",
                        tint: BenchTheme.clipboard,
                        width: 132
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: "清空历史记录",
                    subtitle: "可选择保留收藏，或清空全部历史。"
                ) {
                    Button("清空历史…", role: .destructive) { confirmClear = true }
                        .buttonStyle(GhostButtonStyle(tint: BenchTheme.danger, compact: true))
                }

                if let capacityFeedback {
                    SettingsDivider()
                    Text(capacityFeedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }

                if let error = store.persistenceError {
                    SettingsDivider()
                    Text("剪贴板存储失败：\(error)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
            }

            SettingsGroup(
                title: "隐私与忽略应用",
                trailing: ignoreApps.isEmpty ? "未添加" : "已添加 \(ignoreApps.count) 个"
            ) {
                SettingsRow(
                    title: "忽略的 App",
                    subtitle: "1Password、钥匙串等密码管理器已自动忽略。"
                ) {
                    Button("添加…", action: addIgnoredApp)
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .accessibilityLabel("添加忽略的 App")
                }

                if let ignoreAppFeedback {
                    SettingsDivider()
                    Text(ignoreAppFeedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }

                ForEach(ignoreApps, id: \.self) { bundle in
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
                        Button("移除") {
                            ignoreApps.removeAll { $0 == bundle }
                            Defaults.clipboardIgnoreApps = ignoreApps
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .accessibilityLabel("移除 \(bundle)")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .alert("将历史上限改为 \(pendingLimit ?? store.historyLimit) 条？", isPresented: $showCapacityConfirmation) {
            Button("取消", role: .cancel) { pendingLimit = nil }
            Button("调整并移除旧记录", role: .destructive) {
                guard let limit = pendingLimit else { return }
                pendingLimit = nil
                changeLimit(limit, confirmed: true)
            }
        } message: {
            Text("将移除最早的 \(pendingRemovalCount) 条未收藏记录，收藏会保留。")
        }
        .alert("清空剪贴板历史？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive) { store.clearAll() }
            Button("保留收藏") { store.clearAll(keepingPinned: true) }
        } message: {
            Text("“保留收藏”只删除未收藏的记录；“清空全部”也会删除收藏。删除后不可恢复。")
        }
    }

    private func changeLimit(_ limit: Int, confirmed: Bool = false) {
        capacityFeedback = nil
        switch store.changeHistoryLimit(limit, allowRemovingPrevious: confirmed) {
        case .applied: break
        case .needsConfirmation(let count):
            pendingLimit = limit
            pendingRemovalCount = count
            showCapacityConfirmation = true
        case .failed:
            capacityFeedback = "保留条数未更改，请检查历史存储后重试。"
        }
    }

    private func addIgnoredApp() {
        switch ApplicationPicker.pick() {
        case .success(nil): break
        case .success(let selection?):
            let updated = ApplicationSelection.adding(selection, to: ignoreApps)
            if updated != ignoreApps {
                ignoreApps = updated
                Defaults.clipboardIgnoreApps = ignoreApps
                ignoreAppFeedback = "已添加 \(selection.name)。"
            } else {
                ignoreAppFeedback = "\(selection.name) 已在列表中。"
            }
        case .failure(let error):
            ignoreAppFeedback = error.localizedDescription
        }
    }
}
