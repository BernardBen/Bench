import AppKit
import SwiftUI

// MARK: - Lightbox layout & state

enum ClipboardImageLightboxLayout {
    static let minimumSize = NSSize(width: 440, height: 340)
    static let chromeHeight: CGFloat = 52
    static let contentPadding: CGFloat = 24
    static let maxScreenCoverage: CGFloat = 0.86

    static func preferredPanelSize(for imageSize: NSSize, visibleFrame: NSRect) -> NSSize {
        let maxW = max(minimumSize.width, floor(visibleFrame.width * maxScreenCoverage))
        let maxH = max(minimumSize.height, floor(visibleFrame.height * maxScreenCoverage))
        guard imageSize.width > 0, imageSize.height > 0 else {
            return NSSize(width: min(760, maxW), height: min(560, maxH))
        }

        let availW = max(200, maxW - contentPadding * 2)
        let availH = max(200, maxH - chromeHeight - contentPadding * 2)
        let fitScale = min(1.0, min(availW / imageSize.width, availH / imageSize.height))
        let fittedW = imageSize.width * fitScale + contentPadding * 2
        let fittedH = imageSize.height * fitScale + chromeHeight + contentPadding * 2

        return NSSize(
            width: round(min(maxW, max(minimumSize.width, fittedW))),
            height: round(min(maxH, max(minimumSize.height, fittedH)))
        )
    }
}

@MainActor
final class ClipboardImageLightboxModel: ObservableObject {
    @Published var item: ClipItem?
    @Published var image: NSImage?
    @Published var zoomScale: CGFloat = 1.0
    @Published var panOffset: CGSize = .zero

    static let minZoom: CGFloat = 0.5
    static let maxZoom: CGFloat = 6.0

    func present(item: ClipItem, image: NSImage) {
        self.item = item
        self.image = image
        self.zoomScale = 1.0
        self.panOffset = .zero
    }

    func zoomIn() {
        setZoom(zoomScale * 1.25)
    }

    func zoomOut() {
        setZoom(zoomScale / 1.25)
    }

    func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
    }

    func setZoom(_ value: CGFloat) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, value))
        zoomScale = clamped
        if clamped <= 1.0 {
            panOffset = .zero
        }
    }

    var zoomPercentageText: String {
        "\(Int(round(zoomScale * 100)))%"
    }
}

// MARK: - Lightbox panel controller

@MainActor
final class ClipboardImageLightboxController {
    let model = ClipboardImageLightboxModel()

    var onPaste: ((ClipItem) -> Void)?
    var onCopy: ((ClipItem) -> Void)?
    var onPinToDesktop: ((ClipItem) -> Void)?
    var onDidClose: (() -> Void)?

    private var panel: ClipPanel?
    private var keyMonitor: Any?

    var isVisible: Bool { panel?.isVisible ?? false }
    var activeItemID: UUID? { isVisible ? model.item?.id : nil }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    func show(item: ClipItem, image: NSImage, relativeTo referenceScreen: NSScreen?) {
        model.present(item: item, image: image)

        let screen = referenceScreen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let targetSize = ClipboardImageLightboxLayout.preferredPanelSize(
            for: image.size,
            visibleFrame: visibleFrame
        )

        let panel = self.panel ?? makePanel(size: targetSize)
        self.panel = panel
        let origin = NSPoint(
            x: round(visibleFrame.midX - targetSize.width * 0.5),
            y: round(visibleFrame.midY - targetSize.height * 0.5)
        )
        panel.setFrame(NSRect(origin: origin, size: targetSize), display: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func close() {
        removeKeyMonitor()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        model.item = nil
        model.image = nil
        onDidClose?()
    }

    private func makePanel(size: NSSize) -> ClipPanel {
        let panel = ClipPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow
        panel.contentView = NSHostingView(rootView: ClipboardImageLightboxView(
            model: model,
            onCopy: { [weak self] item in self?.onCopy?(item) },
            onPaste: { [weak self] item in
                self?.close()
                self?.onPaste?(item)
            },
            onPinToDesktop: { [weak self] item in
                self?.close()
                self?.onPinToDesktop?(item)
            },
            onClose: { [weak self] in self?.close() }
        ))
        return panel
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            switch event.keyCode {
            case 53, 49: // Esc or Space
                self.close()
                return nil
            case 24, 69: // = / +
                self.model.zoomIn()
                return nil
            case 27, 78: // -
                self.model.zoomOut()
                return nil
            case 29, 82: // 0
                self.model.resetZoom()
                return nil
            case 36, 76: // Return -> paste
                if let item = self.model.item {
                    self.close()
                    self.onPaste?(item)
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

// MARK: - SwiftUI lightbox view

private struct ClipboardImageLightboxView: View {
    @ObservedObject var model: ClipboardImageLightboxModel
    var onCopy: (ClipItem) -> Void
    var onPaste: (ClipItem) -> Void
    var onPinToDesktop: (ClipItem) -> Void = { _ in }
    var onClose: () -> Void

    @State private var dragStartOffset: CGSize?
    @State private var pinchBaseZoom: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.18)
            imageCanvas
        }
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blending: .behindWindow)
                Color(hex: 0x121318).opacity(0.86)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(BenchTheme.clipboard)

            if let sizeText = model.item?.imageSize, !sizeText.isEmpty {
                Text(sizeText)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
            } else {
                Text("图片预览")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
            }

            Spacer()

            HStack(spacing: 4) {
                lightboxIconButton(symbol: "minus.magnifyingglass", help: "缩小 (-)") {
                    model.zoomOut()
                }
                Button {
                    model.resetZoom()
                } label: {
                    Text(model.zoomPercentageText)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(minWidth: 44)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("还原适应窗口 (0)")
                lightboxIconButton(symbol: "plus.magnifyingglass", help: "放大 (+)") {
                    model.zoomIn()
                }
            }

            if let item = model.item {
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
                Button("复制") { onCopy(item) }
                    .buttonStyle(GhostButtonStyle(compact: true))
                Button("粘贴") { onPaste(item) }
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.clipboard, compact: true))
            }

            lightboxIconButton(symbol: "xmark", help: "关闭 (Space / Esc)", action: onClose)
        }
        .padding(.horizontal, 14)
        .frame(height: ClipboardImageLightboxLayout.chromeHeight)
    }

    private var imageCanvas: some View {
        GeometryReader { _ in
            ZStack {
                Color.black.opacity(0.24)
                if let image = model.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .scaleEffect(model.zoomScale)
                        .offset(model.panOffset)
                        .padding(ClipboardImageLightboxLayout.contentPadding)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    guard model.zoomScale > 1.0 else { return }
                                    if dragStartOffset == nil { dragStartOffset = model.panOffset }
                                    let base = dragStartOffset ?? .zero
                                    model.panOffset = CGSize(
                                        width: base.width + value.translation.width,
                                        height: base.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in dragStartOffset = nil }
                        )
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    if pinchBaseZoom == nil { pinchBaseZoom = model.zoomScale }
                                    model.setZoom((pinchBaseZoom ?? 1.0) * value)
                                }
                                .onEnded { _ in pinchBaseZoom = nil }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                if model.zoomScale > 1.05 {
                                    model.resetZoom()
                                } else {
                                    model.setZoom(2.0)
                                }
                            }
                        }
                }
            }
            .clipped()
        }
    }

    private func lightboxIconButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
