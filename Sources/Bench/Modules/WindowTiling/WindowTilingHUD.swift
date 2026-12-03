import SwiftUI
import AppKit

@MainActor
final class WindowTilingHUD {
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private let state = HUDState()

    @MainActor
    private final class HUDState: ObservableObject {
        @Published var message: String = ""
        @Published var icon: String = "rectangle.split.2x1"
    }

    func show(message: String, icon: String = "rectangle.split.2x1", duration: TimeInterval = 2.2) {
        guard !RuntimeConfiguration.isUIInspection else { return }
        hideWorkItem?.cancel()

        state.message = message
        state.icon = icon

        let panel = ensurePanel()
        if let hosting = panel.contentView as? NSHostingView<WindowTilingHUDView> {
            hosting.layoutSubtreeIfNeeded()
            let fitting = hosting.fittingSize
            let width = max(220, min(520, ceil(fitting.width)))
            let height = max(36, ceil(fitting.height))
            panel.setContentSize(NSSize(width: width, height: height))
        }
        position(panel)
        panel.orderFrontRegardless()

        let item = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.ignoresMouseEvents = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.hidesOnDeactivate = false
        created.contentView = NSHostingView(rootView: WindowTilingHUDView(state: state))
        self.panel = created
        return created
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.minY + 46
        panel.setFrameOrigin(NSPoint(x: Foundation.round(x), y: Foundation.round(y)))
    }

    private struct WindowTilingHUDView: View {
        @ObservedObject var state: HUDState

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: state.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x72A6E2))
                Text(state.message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(Color(hex: 0x131922).opacity(0.94))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
            )
        }
    }
}
