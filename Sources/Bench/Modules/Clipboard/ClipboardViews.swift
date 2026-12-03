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

    @FocusState private var searchFocused: Bool
    @State private var hovered: UUID?

    var body: some View {
        let snapshot = model.snapshot
        let selectedItem = snapshot.selectedItem(for: model.selection)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(BenchTheme.clipboard)
                Text("剪贴板历史")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.78))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 32)
            .contentShape(Rectangle())
            .benchWindowDraggable()
            .help("拖动标题移动面板")
            header
            filterBar
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            HStack(spacing: 0) {
                list(snapshot)
                    .frame(width: 418)
                Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
                preview(selectedItem)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            footer(selectedItem: selectedItem)
        }
        .frame(width: 724, height: 552)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
        )
        // NSPanel supplies the window shadow. A second shadow here would
        // rasterize the entire panel, including the changing list/preview.
        .preferredColorScheme(.dark)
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

    private var panelBackground: some View {
        // Preserve the dark HUD palette without sampling whatever lies behind
        // the window on each redraw of the list or preview.
        LinearGradient(colors: [Color(hex: 0x161B24), Color(hex: 0x0B0E14)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                TextField("搜索剪贴板（⌘F）", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(ClipFilter.Kind.allCases, id: \.self) { kind in
                Button {
                    model.filter = kind
                } label: {
                    Text(kind.rawValue)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.filter == kind ? Color(hex: 0x0A1118) : Color.white.opacity(0.6))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(model.filter == kind ? BenchTheme.clipboard : Color.white.opacity(0.055))
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("\(store.items.count) 条")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.35))
        }
        .padding(.horizontal, 16)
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
                        .foregroundStyle(Color.white.opacity(0.22))
                    Text(model.query.isEmpty ? "复制点什么试试" : "没有匹配的记录")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.35))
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
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.kind.title)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(item.kind.tint.opacity(0.9))
                    if let source = item.sourceName, Defaults.clipboardShowSourceApp {
                        Text("·").foregroundStyle(.white.opacity(0.2))
                        Text(source)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.38))
                            .lineLimit(1)
                    }
                    Text("·").foregroundStyle(.white.opacity(0.2))
                    Text(Fmt.ago(item.createdAt))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.38))
                }
            }
            Spacer(minLength: 4)
            if let quickPasteNumber {
                KeyCap(text: "\(quickPasteNumber)")
                    .help("按 \(quickPasteNumber) 快速粘贴第 \(quickPasteNumber) 条记录")
            }
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(BenchTheme.accent.opacity(0.85))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? BenchTheme.clipboard.opacity(0.16) : (hovered == item.id ? Color.white.opacity(0.04) : .clear))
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
                HStack {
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

                    Spacer()
                    Button {
                        onTogglePin(item.id)
                    } label: {
                        Image(systemName: item.pinned ? "pin.fill" : "pin")
                            .font(.system(size: 10.5))
                            .foregroundStyle(item.pinned ? BenchTheme.accent : .white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .help(item.pinned ? "取消收藏" : "收藏")
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

                previewBody(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 16)

                Spacer(minLength: 6)

                HStack(spacing: 8) {
                    Button("粘贴") { onPaste(item, false) }
                        .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.clipboard, compact: true))
                    if let plainTitle = item.plainTextActionTitle {
                        Button(plainTitle) { onPaste(item, true) }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }
                    Spacer()
                    Text(Fmt.ago(item.createdAt))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.3))
                }
                .padding(16)
                .buttonStyle(.plain)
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
                VStack(spacing: 10) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.8)
                        )
                    Text(item.imageSize ?? "")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.35))
                }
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
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                Text((path as NSString).deletingLastPathComponent)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.white.opacity(0.35))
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
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                KeyCap(text: "1–5").environment(\.colorScheme, .dark)
                Text("快贴").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
            }
            HStack(spacing: 4) {
                KeyCap(text: "↑↓").environment(\.colorScheme, .dark)
                Text("选择").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
            }
            HStack(spacing: 4) {
                KeyCap(text: "↩").environment(\.colorScheme, .dark)
                Text("粘贴").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
            }
            if let plainTitle = selectedItem?.plainTextActionTitle {
                HStack(spacing: 4) {
                    KeyCap(text: "⇧↩").environment(\.colorScheme, .dark)
                    Text(plainTitle).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
                }
            }
            HStack(spacing: 4) {
                KeyCap(text: "⌫").environment(\.colorScheme, .dark)
                Text("删除").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
            }
            HStack(spacing: 4) {
                KeyCap(text: "⌘P").environment(\.colorScheme, .dark)
                Text("收藏").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.35))
            }
            Spacer()
            if AXIsProcessTrusted() {
                Label("可直接粘贴", systemImage: "checkmark.seal")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.35))
            } else {
                Label("授权辅助功能后可自动粘贴", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9.5))
                    .foregroundStyle(BenchTheme.accent.opacity(0.8))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color.white.opacity(0.025))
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
    @State private var expanded = false

    var body: some View {
        let preview = ClipboardPanelText.preview(text)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(expanded ? text : preview.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.82))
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
                    .fill(Color.white.opacity(0.035))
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
