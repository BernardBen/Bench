import SwiftUI
import AppKit

struct LaunchpadRenderedCell: Equatable {
    let slotIndex: Int
    let appID: String
    let cellFrame: CGRect
    let iconFrame: CGRect
    let labelFrame: CGRect
}

struct LaunchpadGridRenderKey: PreferenceKey {
    static var defaultValue: [LaunchpadRenderedCell] = []
    static func reduce(value: inout [LaunchpadRenderedCell], nextValue: () -> [LaunchpadRenderedCell]) {
        value.append(contentsOf: nextValue())
    }
}

private struct GridComponentFrame: Equatable {
    enum Part { case cell, icon, label }
    let slot: Int
    let appID: String
    let part: Part
    let frame: CGRect
}

private struct GridComponentFramesKey: PreferenceKey {
    static var defaultValue: [GridComponentFrame] = []
    static func reduce(value: inout [GridComponentFrame], nextValue: () -> [GridComponentFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// Subtle native-style press feedback for Launchpad app & folder tiles.
private struct LaunchpadIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.14 : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// Native-style frosted folder tile with a 3×3 mini-icon preview grid.
struct LaunchpadFolderTileIcon: View {
    let folder: LaunchpadFolder
    let size: CGFloat
    @ObservedObject var iconCache: LaunchpadIconCache

    var body: some View {
        let corner = size * 0.22
        let pad = max(5, size * 0.10)
        let gap = max(2, size * 0.045)
        let miniSize = max(8, (size - pad * 2 - gap * 2) / 3)
        let preview = Array(folder.apps.prefix(9))

        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9)
                )

            VStack(spacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<3, id: \.self) { col in
                            let index = row * 3 + col
                            if preview.indices.contains(index) {
                                miniIcon(preview[index])
                                    .frame(width: miniSize, height: miniSize)
                            } else {
                                Color.clear.frame(width: miniSize, height: miniSize)
                            }
                        }
                    }
                }
            }
            .padding(pad)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
    }

    @ViewBuilder
    private func miniIcon(_ app: LaunchpadApp) -> some View {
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

/// A desktop-style table of 35 fixed rectangles. No Grid/Stack determines row
/// heights from names, icon contents, or the number of occupied slots.
struct LaunchpadFixedGrid: View {
    let items: [LaunchpadGridItem]
    let layout: LaunchpadLayout
    @ObservedObject var iconCache: LaunchpadIconCache
    var selectedAppID: String? = nil
    var draggedItemID: String? = nil
    var mergeTargetItemID: String? = nil
    var recordsRenderGeometry = false
    var reportsHitFrames = true
    let openApp: (LaunchpadApp) -> Void
    let openFolder: (LaunchpadFolder) -> Void

    init(
        apps: [LaunchpadApp],
        layout: LaunchpadLayout,
        iconCache: LaunchpadIconCache,
        selectedAppID: String? = nil,
        recordsRenderGeometry: Bool = false,
        reportsHitFrames: Bool = true,
        open: @escaping (LaunchpadApp) -> Void
    ) {
        self.items = apps.map(LaunchpadGridItem.app)
        self.layout = layout
        self.iconCache = iconCache
        self.selectedAppID = selectedAppID
        self.draggedItemID = nil
        self.mergeTargetItemID = nil
        self.recordsRenderGeometry = recordsRenderGeometry
        self.reportsHitFrames = reportsHitFrames
        self.openApp = open
        self.openFolder = { _ in }
    }

    init(
        items: [LaunchpadGridItem],
        layout: LaunchpadLayout,
        iconCache: LaunchpadIconCache,
        selectedAppID: String? = nil,
        draggedItemID: String? = nil,
        mergeTargetItemID: String? = nil,
        recordsRenderGeometry: Bool = false,
        reportsHitFrames: Bool = true,
        openApp: @escaping (LaunchpadApp) -> Void,
        openFolder: @escaping (LaunchpadFolder) -> Void
    ) {
        self.items = items
        self.layout = layout
        self.iconCache = iconCache
        self.selectedAppID = selectedAppID
        self.draggedItemID = draggedItemID
        self.mergeTargetItemID = mergeTargetItemID
        self.recordsRenderGeometry = recordsRenderGeometry
        self.reportsHitFrames = reportsHitFrames
        self.openApp = openApp
        self.openFolder = openFolder
    }

    private let coordinateSpace = "fixed-launchpad-grid"

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.slots) { slot in
                if items.indices.contains(slot.index) {
                    let item = items[slot.index]
                    let isSelected = isItemSelected(item)
                    let isDragged = draggedItemID == item.id
                    let isMergeTarget = mergeTargetItemID == item.id
                    Button {
                        switch item {
                        case .app(let app): openApp(app)
                        case .folder(let folder): openFolder(folder)
                        }
                    } label: {
                        ZStack(alignment: .topLeading) {
                            itemIcon(item, size: slot.iconFrame.width)
                                .frame(width: slot.iconFrame.width, height: slot.iconFrame.height)
                                .scaleEffect(isMergeTarget ? 1.12 : 1.0)
                                .overlay {
                                    if isMergeTarget {
                                        RoundedRectangle(cornerRadius: slot.iconFrame.width * 0.24, style: .continuous)
                                            .fill(Color.white.opacity(0.20))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: slot.iconFrame.width * 0.24, style: .continuous)
                                                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
                                            )
                                            .scaleEffect(1.16)
                                    }
                                }
                                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isMergeTarget)
                                .background(measure(.icon, slot: slot, item: item))
                                .position(x: slot.iconFrame.midX, y: slot.iconFrame.midY)
                            Text(LaunchpadTitlePolicy.displayText(item.displayName))
                                .font(.system(size: layout.labelFontSize, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(LaunchpadTitlePolicy.lineLimit)
                                .truncationMode(.tail)
                                .frame(width: slot.labelFrame.width, height: slot.labelFrame.height)
                                .clipped()
                                .background(measure(.label, slot: slot, item: item))
                                .position(x: slot.labelFrame.midX, y: slot.labelFrame.midY)
                        }
                        .frame(width: slot.cellFrame.width, height: slot.cellFrame.height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(LaunchpadIconButtonStyle())
                    .opacity(isDragged ? 0.14 : 1.0)
                    .frame(width: slot.cellFrame.width, height: slot.cellFrame.height)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(isSelected ? 0.75 : 0), lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                    .help(item.displayName)
                    .accessibilityLabel(item.displayName)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .background(measure(.cell, slot: slot, item: item))
                    .background {
                        if reportsHitFrames {
                            GeometryReader { proxy in
                                Color.clear.preference(key: LaunchpadGridHitFramesKey.self,
                                                       value: [proxy.frame(in: .named("launchpad"))])
                            }
                        }
                    }
                    .position(x: slot.cellFrame.midX, y: slot.cellFrame.midY)
                }
            }
        }
        .frame(width: layout.gridWidth, height: layout.gridHeight, alignment: .topLeading)
        .coordinateSpace(name: coordinateSpace)
        .backgroundPreferenceValue(GridComponentFramesKey.self) { frames in
            if recordsRenderGeometry {
                Color.clear.preference(key: LaunchpadGridRenderKey.self, value: renderedCells(frames))
            }
        }
    }

    private func isItemSelected(_ item: LaunchpadGridItem) -> Bool {
        guard let selectedAppID else { return false }
        if case .app(let app) = item { return app.id == selectedAppID }
        return false
    }

    private func measureID(for item: LaunchpadGridItem) -> String {
        switch item {
        case .app(let app): return app.id
        case .folder(let folder): return folder.id
        }
    }

    @ViewBuilder
    private func itemIcon(_ item: LaunchpadGridItem, size: CGFloat) -> some View {
        switch item {
        case .app(let app):
            icon(app)
        case .folder(let folder):
            LaunchpadFolderTileIcon(folder: folder, size: size, iconCache: iconCache)
        }
    }

    @ViewBuilder
    private func icon(_ app: LaunchpadApp) -> some View {
        if let image = iconCache.cachedIcon(for: app) {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(nsImage: iconCache.placeholder)
                .resizable()
                .interpolation(.high)
                .opacity(0.28)
        }
    }

    @ViewBuilder
    private func measure(_ part: GridComponentFrame.Part, slot: LaunchpadSlot, item: LaunchpadGridItem) -> some View {
        // Detailed icon/label measurement is diagnostic only, never three extra
        // GeometryReaders per cell during normal scroll animations.
        if recordsRenderGeometry {
            GeometryReader { proxy in
                Color.clear.preference(key: GridComponentFramesKey.self,
                                       value: [GridComponentFrame(slot: slot.index, appID: measureID(for: item), part: part,
                                                                  frame: proxy.frame(in: .named(coordinateSpace)))])
            }
        }
    }

    private func renderedCells(_ frames: [GridComponentFrame]) -> [LaunchpadRenderedCell] {
        layout.slots.compactMap { slot in
            guard items.indices.contains(slot.index) else { return nil }
            let id = measureID(for: items[slot.index])
            let components = frames.filter { $0.slot == slot.index && $0.appID == id }
            guard let cell = components.first(where: { $0.part == .cell }),
                  let icon = components.first(where: { $0.part == .icon }),
                  let label = components.first(where: { $0.part == .label }) else { return nil }
            return LaunchpadRenderedCell(slotIndex: slot.index, appID: id, cellFrame: cell.frame,
                                         iconFrame: icon.frame, labelFrame: label.frame)
        }
    }
}
