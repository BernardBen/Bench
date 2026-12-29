import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Lightweight editable inline OCR popover (anchored next to selection)

@MainActor
final class CaptureQuickOCRViewModel: ObservableObject {
    @Published var editableText: String = ""
    @Published var isRecognizing: Bool = true
    @Published var ocrResult: CaptureOCRResult?
    @Published var barcodes: [CaptureBarcodeHit] = []

    func load(image: CGImage) async {
        isRecognizing = true
        async let ocr = CaptureVisionService.recognizeText(in: image)
        async let codes = CaptureVisionService.detectBarcodes(in: image)
        let (ocrOut, codeOut) = await (ocr, codes)
        guard !Task.isCancelled else { return }
        ocrResult = ocrOut
        editableText = ocrOut.fullText
        barcodes = codeOut
        isRecognizing = false
    }

    /// Non-destructive one-shot cleanup of blank lines in the user's current editable text.
    func compactBlankLines() {
        editableText = editableText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    func makeSessionForTranslation() -> CaptureOCRSession? {
        guard let base = ocrResult else { return nil }
        return CaptureOCRSession(ocrResult: base, barcodes: barcodes)
    }
}

private final class QuickOCRPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class CaptureQuickOCRController: NSObject, NSWindowDelegate {
    private var panel: QuickOCRPanelWindow?
    private var loadTask: Task<Void, Never>?

    func present(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        selectionScreenRect: NSRect,
        onOpenTranslate: @escaping (CGImage, CGFloat, CaptureOCRSession?) -> Void
    ) {
        close()

        let vm = CaptureQuickOCRViewModel()
        let screen = NSScreen.screens.first { $0.frame.intersects(selectionScreenRect) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let initialSize = NSSize(width: 360, height: 240)
        let initialFrame = Self.computeAnchorFrame(
            panelSize: initialSize,
            selectionRect: selectionScreenRect,
            visibleFrame: visible,
            isLongText: false
        )

        let win = QuickOCRPanelWindow(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        win.level = .floating
        win.isFloatingPanel = true
        win.hidesOnDeactivate = false
        win.isReleasedWhenClosed = false
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.isMovableByWindowBackground = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.delegate = self

        win.contentView = NSHostingView(rootView: CaptureQuickOCRView(
            model: vm,
            onTranslate: { [weak self, weak vm] in
                let session = vm?.makeSessionForTranslation()
                self?.close()
                onOpenTranslate(cgImage, scaleFactor, session)
            },
            onClose: { [weak self] in self?.close() }
        ))

        self.panel = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        loadTask = Task { @MainActor [weak self, weak win] in
            await vm.load(image: cgImage)
            guard !Task.isCancelled, let self, let win, self.panel === win else { return }
            let charCount = vm.editableText.count
            let lineCount = max(1, vm.editableText.components(separatedBy: .newlines).count)
            let isLongText = charCount > 360 || lineCount > 10
            let targetWidth: CGFloat = isLongText ? 440 : min(400, max(320, CGFloat(charCount) * 3.5 + 240))
            let targetHeight: CGFloat = isLongText ? 400 : min(340, max(190, CGFloat(lineCount) * 24 + 128))
            let newFrame = Self.computeAnchorFrame(
                panelSize: NSSize(width: targetWidth, height: targetHeight),
                selectionRect: selectionScreenRect,
                visibleFrame: visible,
                isLongText: isLongText
            )
            win.setFrame(newFrame, display: true, animate: true)
        }
    }

    func close() {
        loadTask?.cancel()
        loadTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        loadTask?.cancel()
        loadTask = nil
        panel?.contentView = nil
        panel = nil
    }

    static func computeAnchorFrame(
        panelSize: NSSize,
        selectionRect: NSRect,
        visibleFrame: NSRect,
        isLongText: Bool
    ) -> NSRect {
        let gap: CGFloat = 10
        if isLongText {
            let x = round(visibleFrame.midX - panelSize.width * 0.5)
            let y = round(max(visibleFrame.minY + 12, visibleFrame.maxY - panelSize.height - 64))
            return NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
        }

        var x = selectionRect.maxX + gap
        if x + panelSize.width > visibleFrame.maxX - 8 {
            x = selectionRect.minX - panelSize.width - gap
        }
        if x < visibleFrame.minX + 8 {
            x = min(max(visibleFrame.minX + 8, selectionRect.midX - panelSize.width * 0.5),
                    visibleFrame.maxX - panelSize.width - 8)
        }
        var y = selectionRect.maxY - panelSize.height
        y = min(max(visibleFrame.minY + 8, y), visibleFrame.maxY - panelSize.height - 8)
        return NSRect(x: round(x), y: round(y), width: panelSize.width, height: panelSize.height)
    }
}

private struct CaptureQuickOCRView: View {
    @ObservedObject var model: CaptureQuickOCRViewModel
    var onTranslate: () -> Void
    var onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BenchTheme.capture)
                Text("离线识字")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)

                if model.isRecognizing {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("\(model.editableText.count) 字")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(BenchTheme.tertiary)
                }

                Spacer()

                Button("去空行") { model.compactBlankLines() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(model.editableText.isEmpty)

                Button("翻译") { onTranslate() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(model.ocrResult?.lines.isEmpty ?? true)

                Button { onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(BenchTheme.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider().overlay(BenchTheme.stroke)

            // Keep TextEditor mounted permanently so clearing text never destroys the editor.
            ZStack(alignment: .topLeading) {
                if model.isRecognizing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在离线识别文字…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(BenchTheme.secondary)
                    }
                    .padding(12)
                } else {
                    TextEditor(text: $model.editableText)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(BenchTheme.text)
                        .padding(8)

                    if model.editableText.isEmpty {
                        Text("选区内未检测到文字（可直接输入或粘贴）")
                            .font(.system(size: 12.5))
                            .foregroundStyle(BenchTheme.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BenchTheme.controlTrack.opacity(0.65))

            if !model.barcodes.isEmpty {
                Divider().overlay(BenchTheme.stroke)
                CaptureBarcodeStripView(barcodes: model.barcodes)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }

            Divider().overlay(BenchTheme.stroke)

            HStack(spacing: 8) {
                Text("可直接编辑后复制")
                    .font(.system(size: 10.5))
                    .foregroundStyle(BenchTheme.tertiary)
                Spacer()
                if let table = model.ocrResult?.markdownTable {
                    Button("复制表格") {
                        CaptureBarcodeStripView.copyText(table, tip: "已复制 Markdown 表格")
                        onClose()
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }
                Button("复制并关闭") {
                    guard !model.editableText.isEmpty else { return }
                    CaptureBarcodeStripView.copyText(model.editableText, tip: "已复制识别文字")
                    onClose()
                }
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.editableText.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(scheme == .dark ? BenchTheme.panelDark : BenchTheme.panelLight)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BenchTheme.strokeStrong, lineWidth: 1)
        )
        .onExitCommand { onClose() }
    }
}
