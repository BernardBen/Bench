import SwiftUI
import AppKit

struct LaunchpadHitFramesKey: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct LaunchpadGridHitFramesKey: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct LaunchpadView: View {
    @ObservedObject var controller: LaunchpadController
    let session: UUID
    @FocusState private var searchFocused: Bool
    @State private var appeared = false

    var body: some View {
        GeometryReader { proxy in
            let metrics = LaunchpadLayout(size: proxy.size, bottomDockInset: controller.safeArea.bottom,
                                          leftInset: controller.safeArea.left, rightInset: controller.safeArea.right)
            content(metrics, pageWidth: proxy.size.width)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared ? 1 : 0.94)
        }
        .onAppear {
            searchFocused = true
            withAnimation(.easeOut(duration: 0.24)) { appeared = true }
        }
    }

    @ViewBuilder
    private func content(_ metrics: LaunchpadLayout, pageWidth: CGFloat) -> some View {
        ZStack {
            VisualEffectView(material: .fullScreenUI, blending: .behindWindow, state: .active)
                .ignoresSafeArea()
            Color.black.opacity(0.12).ignoresSafeArea()
            Color.black.opacity(0.08)
                .ignoresSafeArea()


            searchBar
                .frame(width: metrics.searchFrame.width, height: metrics.searchFrame.height)
                .position(x: metrics.searchFrame.midX, y: metrics.searchFrame.midY)

            if controller.filteredApps.isEmpty {
                Text("没有找到 App")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .position(x: metrics.size.width / 2, y: metrics.gridViewportFrame.midY)
            } else {
                pageDeck(metrics, pageWidth: pageWidth)
                    .frame(width: metrics.gridViewportFrame.width, height: metrics.gridViewportFrame.height,
                           alignment: .topLeading)
                    .clipped()
                    .position(x: metrics.gridViewportFrame.midX, y: metrics.gridViewportFrame.midY)
                    .blur(radius: controller.openFolder != nil ? 6 : 0)
                    .scaleEffect(controller.openFolder != nil ? 0.97 : 1.0)
                    .animation(.easeOut(duration: 0.20), value: controller.openFolderID != nil)
            }

            if let folder = controller.openFolder {
                LaunchpadFolderOverlay(
                    folder: folder,
                    metrics: metrics,
                    controller: controller,
                    iconCache: controller.iconCache,
                    dragState: controller.dragState
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            LaunchpadFloatingDragOverlay(
                dragState: controller.dragState,
                iconCache: controller.iconCache,
                iconSize: metrics.iconSize
            )
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: controller.openFolderID)
        .coordinateSpace(name: "launchpad")
        .onPreferenceChange(LaunchpadGridHitFramesKey.self) { frames in
            guard !controller.isDeckMoving else { return }
            controller.recordObservedGridFrames(frames, session: session)
        }
        .backgroundPreferenceValue(LaunchpadGridHitFramesKey.self) { frames in
            Color.clear.preference(key: LaunchpadHitFramesKey.self, value: frames.compactMap { frame in
                let clipped = frame.intersection(metrics.gridViewportFrame)
                return clipped.isNull || clipped.isEmpty ? nil : clipped
            })
        }
        .onPreferenceChange(LaunchpadHitFramesKey.self) { frames in
            guard !controller.isDeckMoving else { return }
            controller.updateHitFrames(frames, session: session)
        }
    }

    private func pageDeck(_ metrics: LaunchpadLayout, pageWidth: CGFloat) -> some View {
        LaunchpadDeckTrack(motion: controller.deckMotion) {
            ZStack(alignment: .topLeading) {
                ForEach(controller.renderedPages) { page in
                    LaunchpadPageGridHost(
                        page: page,
                        metrics: metrics,
                        iconCache: controller.iconCache,
                        dragState: controller.dragState,
                        selectedAppID: controller.selectedAppID,
                        reportsHitFrames: page.index == controller.deck.anchorPage && !controller.isDeckMoving && controller.openFolderID == nil,
                        openApp: controller.open,
                        openFolder: controller.openFolder
                    )
                    .transaction { $0.animation = nil }
                    .compositingGroup()
                    .offset(x: metrics.gridFrame.minX - metrics.leftInset,
                            y: metrics.gridFrame.minY - metrics.gridViewportFrame.minY)
                    .frame(width: metrics.gridViewportFrame.width, height: metrics.gridViewportFrame.height,
                           alignment: .topLeading)
                    .offset(x: CGFloat(page.index - controller.deck.anchorPage) * pageWidth)
                    .transition(.identity)
                }
            }
        }
        .frame(width: metrics.gridViewportFrame.width, height: metrics.gridViewportFrame.height,
               alignment: .topLeading)
        .clipped()
        .onAppear { controller.updatePageWidth(pageWidth) }
        .benchOnChange(of: pageWidth) { controller.updatePageWidth($0) }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.white.opacity(0.65))
            TextField("搜索", text: $controller.search)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .focused($searchFocused)
            if !controller.search.isEmpty {
                Button { controller.search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 34)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.8)
        )
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: LaunchpadHitFramesKey.self,
                                       value: [proxy.frame(in: .named("launchpad"))])
            }
        )
    }

}

/// Isolates high-frequency horizontal deck translation (120Hz trackpad/mouse drag
/// and CoreAnimation spring slides) so the surrounding LaunchpadView, blur backdrop,
/// search bar, indicator dots and 35-cell icon grids never re-evaluate per frame.
private struct LaunchpadDeckTrack<Content: View>: View {
    @ObservedObject var motion: LaunchpadDeckMotion
    let content: Content

    init(motion: LaunchpadDeckMotion, @ViewBuilder content: () -> Content) {
        self.motion = motion
        self.content = content()
    }

    var body: some View {
        content
            .compositingGroup()
            .offset(x: motion.translation)
    }
}

private struct LaunchpadPageGridHost: View {
    let page: LaunchpadRenderPage
    let metrics: LaunchpadLayout
    let iconCache: LaunchpadIconCache
    @ObservedObject var dragState: LaunchpadDragState
    let selectedAppID: String?
    let reportsHitFrames: Bool
    let openApp: (LaunchpadApp) -> Void
    let openFolder: (LaunchpadFolder) -> Void

    var body: some View {
        LaunchpadFixedGrid(
            items: page.items,
            layout: metrics,
            iconCache: iconCache,
            selectedAppID: selectedAppID,
            draggedItemID: dragState.draggedItem?.id,
            mergeTargetItemID: dragState.mergeTargetItemID,
            reportsHitFrames: reportsHitFrames,
            openApp: openApp,
            openFolder: openFolder
        )
    }
}


struct LaunchpadPageIndicator: View {
    @ObservedObject var controller: LaunchpadController

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<max(1, controller.pageCount), id: \.self) { index in
                Button { controller.goToPage(index) } label: {
                    Circle()
                        .fill(index == controller.page ? Color.white : Color.white.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(index + 1) 页")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: LaunchpadIndicatorMetrics(pageCount: controller.pageCount).width, height: 18)
        .background(Color.black.opacity(0.24), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
    }
}
