import SwiftUI
import AppKit

/// Pure deterministic geometry for the expanded Launchpad folder overlay so both
/// rendering and AppKit drag hit-testing share exact top-left window coordinates.
/// The panel dynamically expands in width and height as the folder holds more apps.
struct LaunchpadFolderPanelLayout: Equatable {
    let containerSize: CGSize
    let appCount: Int
    let columns: Int
    let visibleRows: Int
    let needsScroll: Bool
    let panelFrame: CGRect
    let titleFrame: CGRect
    let gridOrigin: CGPoint
    let padX: CGFloat
    let padY: CGFloat
    let iconSize: CGFloat
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    let labelFontSize: CGFloat

    init(containerSize: CGSize, baseLayout: LaunchpadLayout, appCount: Int) {
        self.containerSize = containerSize
        self.appCount = max(1, appCount)
        let scale = baseLayout.scale
        let iconSize = min(max(baseLayout.iconSize * 0.92, 68), 96)
        let cellWidth = max(iconSize * 1.38, 114 * scale)
        let cellHeight = iconSize + 36 * scale
        let colSpacing = max(18, 26 * scale)
        let rowSpacing = max(14, 20 * scale)
        let padX = max(28, 36 * scale)
        let padY = max(24, 30 * scale)

        let maxPanelW = max(cellWidth * 2 + colSpacing + padX * 2, containerSize.width - 120)
        let maxPanelH = max(cellHeight + padY * 2, containerSize.height - 190)
        let maxCols = min(7, max(2, Int((maxPanelW - padX * 2 + colSpacing) / (cellWidth + colSpacing))))
        let maxVisibleRows = min(5, max(1, Int((maxPanelH - padY * 2 + rowSpacing) / (cellHeight + rowSpacing))))

        let count = max(1, appCount)
        let desiredCols: Int
        switch count {
        case ...4: desiredCols = max(2, count)
        case 5...8: desiredCols = 4
        case 9...15: desiredCols = 5
        case 16...24: desiredCols = 6
        default: desiredCols = 7
        }
        let cols = min(maxCols, desiredCols)
        let totalRows = (count + cols - 1) / cols
        let visRows = min(maxVisibleRows, max(1, totalRows))

        let gridWidth = CGFloat(cols) * cellWidth + CGFloat(cols - 1) * colSpacing
        let gridHeight = CGFloat(visRows) * cellHeight + CGFloat(visRows - 1) * rowSpacing
        let panelWidth = min(maxPanelW, gridWidth + padX * 2)
        let panelHeight = min(maxPanelH, gridHeight + padY * 2)

        let panelX = (containerSize.width - panelWidth) / 2
        let panelY = (containerSize.height - panelHeight) / 2 + 18
        let panelFrame = CGRect(x: panelX, y: panelY, width: panelWidth, height: panelHeight)
        let titleWidth = min(max(panelWidth - 32, 220), 420)
        let titleFrame = CGRect(
            x: containerSize.width / 2 - titleWidth / 2,
            y: max(24, panelFrame.minY - 54),
            width: titleWidth,
            height: 38
        )

        self.columns = cols
        self.visibleRows = visRows
        self.needsScroll = totalRows > visRows
        self.panelFrame = panelFrame
        self.titleFrame = titleFrame
        self.padX = padX
        self.padY = padY
        self.iconSize = iconSize
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
        self.columnSpacing = colSpacing
        self.rowSpacing = rowSpacing
        self.labelFontSize = max(12, 13 * scale)
        self.gridOrigin = CGPoint(
            x: panelFrame.minX + (panelFrame.width - gridWidth) / 2,
            y: panelFrame.minY + padY
        )
    }

    func cellFrame(at index: Int) -> CGRect {
        let col = index % columns
        let row = index / columns
        let x = gridOrigin.x + CGFloat(col) * (cellWidth + columnSpacing)
        let y = gridOrigin.y + CGFloat(row) * (cellHeight + rowSpacing)
        return CGRect(x: x, y: y, width: cellWidth, height: cellHeight)
    }

    func appIndex(at topLeftPoint: CGPoint, appCount: Int) -> Int? {
        guard panelFrame.contains(topLeftPoint) else { return nil }
        for index in 0..<appCount {
            if cellFrame(at: index).contains(topLeftPoint) {
                return index
            }
        }
        return nil
    }
}

struct LaunchpadFolderOverlay: View {
    let folder: LaunchpadFolder
    let metrics: LaunchpadLayout
    @ObservedObject var controller: LaunchpadController
    @ObservedObject var iconCache: LaunchpadIconCache
    @ObservedObject var dragState: LaunchpadDragState
    @State private var draftName: String = ""
    @FocusState private var titleFocused: Bool

    var body: some View {
        let panel = LaunchpadFolderPanelLayout(
            containerSize: metrics.size,
            baseLayout: metrics,
            appCount: folder.apps.count
        )
        ZStack(alignment: .topLeading) {
            // Dimmed backdrop; clicking outside closes the folder.
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    commitRename()
                    controller.closeFolder()
                }

            // Native-style centered editable folder title above the glass panel.
            TextField("文件夹名称", text: $draftName)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white)
                .focused($titleFocused)
                .onSubmit {
                    commitRename()
                    titleFocused = false
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(titleFocused ? Color.white.opacity(0.14) : Color.clear)
                )
                .frame(width: panel.titleFrame.width, height: panel.titleFrame.height)
                .position(x: panel.titleFrame.midX, y: panel.titleFrame.midY)

            // Frosted glass folder panel, dynamically sized to the folder's app count.
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 28, y: 12)

                ScrollView(.vertical, showsIndicators: panel.needsScroll) {
                    let cols = Array(
                        repeating: GridItem(.fixed(panel.cellWidth), spacing: panel.columnSpacing, alignment: .top),
                        count: panel.columns
                    )
                    LazyVGrid(columns: cols, alignment: .center, spacing: panel.rowSpacing) {
                        ForEach(folder.apps) { app in
                            let isDragged = dragState.draggedItem == .app(app)
                            Button {
                                controller.open(app)
                            } label: {
                                VStack(spacing: 7) {
                                    appIcon(app)
                                        .frame(width: panel.iconSize, height: panel.iconSize)
                                    Text(LaunchpadTitlePolicy.displayText(app.name))
                                        .font(.system(size: panel.labelFontSize, weight: .medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(width: panel.cellWidth - 8)
                                }
                                .frame(width: panel.cellWidth, height: panel.cellHeight, alignment: .top)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .opacity(isDragged ? 0.16 : 1.0)
                            .help(app.name)
                        }
                    }
                    .padding(.vertical, panel.padY)
                    .padding(.horizontal, panel.padX)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
            .frame(width: panel.panelFrame.width, height: panel.panelFrame.height)
            .position(x: panel.panelFrame.midX, y: panel.panelFrame.midY)
            .animation(.spring(response: 0.28, dampingFraction: 0.85), value: folder.apps.count)
        }
        .onAppear {
            draftName = folder.name
        }
        .onChange(of: folder.id) { _ in
            draftName = folder.name
        }
        .onDisappear {
            commitRename()
        }
    }

    private func commitRename() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != folder.name else { return }
        controller.renameFolder(id: folder.id, name: trimmed)
    }

    @ViewBuilder
    private func appIcon(_ app: LaunchpadApp) -> some View {
        if let image = iconCache.cachedIcon(for: app) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
        } else {
            Image(nsImage: iconCache.placeholder)
                .resizable()
                .interpolation(.high)
                .opacity(0.28)
        }
    }
}

/// Floating dragged icon/folder that tracks the cursor smoothly at 120Hz without
/// invalidating the underlying Launchpad grid.
struct LaunchpadFloatingDragOverlay: View {
    @ObservedObject var dragState: LaunchpadDragState
    @ObservedObject var iconCache: LaunchpadIconCache
    let iconSize: CGFloat

    var body: some View {
        if let item = dragState.draggedItem {
            Group {
                switch item {
                case .app(let app):
                    if let image = iconCache.cachedIcon(for: app) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                    } else {
                        Image(nsImage: iconCache.placeholder)
                            .resizable()
                            .interpolation(.high)
                            .opacity(0.4)
                    }
                case .folder(let folder):
                    LaunchpadFolderTileIcon(folder: folder, size: iconSize, iconCache: iconCache)
                }
            }
            .frame(width: iconSize, height: iconSize)
            .scaleEffect(1.12)
            .shadow(color: .black.opacity(0.42), radius: 16, y: 8)
            .position(x: dragState.cursorTopLeft.x, y: dragState.cursorTopLeft.y)
            .allowsHitTesting(false)
        }
    }
}
