import AppKit
import CoreGraphics
import CoreText
import Foundation
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// MARK: - Language direction helper (pure, unit-testable)

enum CaptureTranslateDirection: Equatable, Sendable {
    case toChinese
    case toEnglish

    var targetIdentifier: String {
        switch self {
        case .toChinese: return "zh-Hans"
        case .toEnglish: return "en"
        }
    }

    var label: String {
        switch self {
        case .toChinese: return "译为简体中文"
        case .toEnglish: return "译为 English"
        }
    }

    var shortLabel: String {
        switch self {
        case .toChinese: return "自动 → 中文"
        case .toEnglish: return "自动 → English"
        }
    }

    static func infer(for text: String) -> CaptureTranslateDirection {
        let source = detectSourceLanguageIdentifier(for: text)
        return source.hasPrefix("zh") ? .toEnglish : .toChinese
    }

    static func detectSourceLanguageIdentifier(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .simplifiedChinese: return "zh-Hans"
            case .traditionalChinese: return "zh-Hant"
            case .english: return "en"
            case .japanese: return "ja"
            case .korean: return "ko"
            case .french: return "fr"
            case .german: return "de"
            case .spanish: return "es"
            case .russian: return "ru"
            default: break
            }
        }

        var cjkCount = 0
        var latinCount = 0
        for scalar in trimmed.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) {
                cjkCount += 1
            } else if (0x0041...0x005A).contains(scalar.value) || (0x0061...0x007A).contains(scalar.value) {
                latinCount += 1
            }
        }
        return cjkCount > latinCount ? "zh-Hans" : "en"
    }
}

// MARK: - Thread-safe CoreText in-place translation patch renderer

struct CaptureTranslatedLine: Equatable, Sendable {
    let original: CaptureOCRLine
    let translatedText: String
}

enum CaptureInPlaceTranslateRenderer {
    /// Draws translated text patches directly over the original image using 8-point median
    /// perimeter background sampling and 100% thread-safe CoreText layout (safe off MainActor).
    static func render(
        baseImage: CGImage,
        lines: [CaptureTranslatedLine],
        scaleFactor: CGFloat = 2.0
    ) -> CGImage? {
        guard !lines.isEmpty else { return baseImage }
        let width = baseImage.width
        let height = baseImage.height
        let scale = max(1.0, scaleFactor)

        var pixelBuffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixelBuffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return baseImage }

        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Snapshot raw RGBA bytes once for fast O(1) 8-point median perimeter sampling.
        let snapshotBytes = pixelBuffer

        for entry in lines {
            let text = entry.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            // Convert top-left normalized OCR box into CoreGraphics bottom-left pixel rect.
            let nr = entry.original.normalizedRect
            let topLeftRect = CGRect(
                x: nr.minX * CGFloat(width),
                y: nr.minY * CGFloat(height),
                width: max(16 * scale, nr.width * CGFloat(width)),
                height: max(14 * scale, nr.height * CGFloat(height))
            ).insetBy(dx: -3 * scale, dy: -2 * scale)
             .intersection(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            guard !topLeftRect.isNull, topLeftRect.width >= 8, topLeftRect.height >= 8 else { continue }

            let bg = samplePerimeterMedianColor(in: snapshotBytes, width: width, height: height, topLeftRect: topLeftRect)
            let cgRect = CGRect(
                x: topLeftRect.minX,
                y: CGFloat(height) - topLeftRect.maxY,
                width: topLeftRect.width,
                height: topLeftRect.height
            )

            ctx.saveGState()
            let bgColor = CGColor(
                srgbRed: CGFloat(bg.red) / 255.0,
                green: CGFloat(bg.green) / 255.0,
                blue: CGFloat(bg.blue) / 255.0,
                alpha: 1.0
            )
            ctx.setFillColor(bgColor)
            let patchPath = CGPath(roundedRect: cgRect, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
            ctx.addPath(patchPath)
            ctx.fillPath()

            let luminance = 0.299 * Double(bg.red) + 0.587 * Double(bg.green) + 0.114 * Double(bg.blue)
            let inkColor: CGColor = luminance > 135
                ? CGColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
                : CGColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)

            let minFontPx = 10.0 * scale
            let maxFontPx = 38.0 * scale
            var fontSize = max(minFontPx, min(cgRect.height * 0.72, maxFontPx))
            let textInsetX = 3.0 * scale
            let availW = max(8, cgRect.width - textInsetX * 2)
            let availH = max(8, cgRect.height)

            var chosenFramesetter: CTFramesetter?
            var chosenSize = CGSize.zero

            while fontSize >= minFontPx {
                let ctFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
                    ?? CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
                let attrStr = NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): inkColor
                ])
                let fs = CTFramesetterCreateWithAttributedString(attrStr)
                let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                    fs,
                    CFRange(location: 0, length: attrStr.length),
                    nil,
                    CGSize(width: availW, height: .greatestFiniteMagnitude),
                    nil
                )
                chosenFramesetter = fs
                chosenSize = suggested
                if suggested.height <= availH + 2 * scale {
                    break
                }
                fontSize -= 1.5 * scale
            }

            if let fs = chosenFramesetter {
                let drawH = min(availH, ceil(chosenSize.height) + 2 * scale)
                let drawY = cgRect.minY + max(0, (cgRect.height - drawH) * 0.5)
                let frameRect = CGRect(x: cgRect.minX + textInsetX, y: drawY, width: availW, height: drawH)
                let framePath = CGPath(rect: frameRect, transform: nil)
                let ctFrame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), framePath, nil)
                ctx.textMatrix = .identity
                CTFrameDraw(ctFrame, ctx)
            }
            ctx.restoreGState()
        }

        return ctx.makeImage() ?? baseImage
    }

    private static func samplePerimeterMedianColor(
        in bytes: [UInt8],
        width: Int,
        height: Int,
        topLeftRect r: CGRect
    ) -> CaptureSampledColor {
        let xs = [r.minX + 1, r.midX, r.maxX - 1]
        let ys = [r.minY + 1, r.midY, r.maxY - 1]
        let samplePoints: [(CGFloat, CGFloat)] = [
            (xs[0], ys[0]), (xs[1], ys[0]), (xs[2], ys[0]),
            (xs[0], ys[1]),                 (xs[2], ys[1]),
            (xs[0], ys[2]), (xs[1], ys[2]), (xs[2], ys[2])
        ]
        var reds: [UInt8] = []
        var greens: [UInt8] = []
        var blues: [UInt8] = []
        reds.reserveCapacity(8); greens.reserveCapacity(8); blues.reserveCapacity(8)

        for (fx, fy) in samplePoints {
            let px = min(max(0, Int(fx)), width - 1)
            let py = min(max(0, Int(fy)), height - 1)
            // Memory layout of CGContext with premultipliedLast has row 0 at top.
            let offset = (py * width + px) * 4
            if offset + 2 < bytes.count {
                reds.append(bytes[offset])
                greens.append(bytes[offset + 1])
                blues.append(bytes[offset + 2])
            }
        }
        guard !reds.isEmpty else { return CaptureSampledColor(red: 248, green: 248, blue: 248) }
        reds.sort(); greens.sort(); blues.sort()
        let mid = reds.count / 2
        return CaptureSampledColor(red: reds[mid], green: greens[mid], blue: blues[mid])
    }
}

// MARK: - Dual-pane OCR & offline translation result window

enum CaptureResultInitialMode {
    case ocr
    case translateInPlace
    case translateSideBySide
}

enum CaptureResultTab: String, CaseIterable, Identifiable {
    case text = "识别文字"
    case table = "表格 Markdown"
    case translate = "离线翻译"

    var id: String { rawValue }
}

@MainActor
final class CaptureResultViewModel: ObservableObject {
    let baseImage: CGImage
    let scaleFactor: CGFloat
    let baseNSImage: NSImage

    @Published var activeTab: CaptureResultTab
    @Published var ocrResult: CaptureOCRResult?
    @Published var barcodes: [CaptureBarcodeHit] = []
    @Published var isRecognizing: Bool
    @Published var compactWhitespace = false
    @Published var imageZoomed = false

    @Published var direction: CaptureTranslateDirection = .toChinese
    @Published var translatedFullText: String = ""
    @Published var translatedPairs: [CaptureTranslatedLine] = []
    @Published var translatedImage: NSImage?
    @Published var showInPlaceOverlay: Bool
    @Published var showBilingualLines: Bool
    @Published var isPeekingOriginal = false
    @Published var isTranslating = false
    @Published var translateError: String?
    @Published var translateTrigger: Int = 0

    let startWithTranslation: Bool
    private var renderTask: Task<Void, Never>?

    init(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        mode: CaptureResultInitialMode,
        precomputedSession: CaptureOCRSession? = nil
    ) {
        self.baseImage = cgImage
        self.scaleFactor = max(1.0, scaleFactor)
        self.baseNSImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / self.scaleFactor,
                         height: CGFloat(cgImage.height) / self.scaleFactor)
        )
        self.showInPlaceOverlay = (mode == .translateInPlace)
        self.showBilingualLines = (mode == .translateSideBySide)
        self.startWithTranslation = (mode == .translateInPlace || mode == .translateSideBySide)
        self.activeTab = self.startWithTranslation ? .translate : .text

        if let session = precomputedSession {
            self.ocrResult = session.ocrResult
            self.barcodes = session.barcodes
            self.isRecognizing = false
            if !session.ocrResult.fullText.isEmpty {
                self.direction = CaptureTranslateDirection.infer(for: session.ocrResult.fullText)
                if self.startWithTranslation {
                    self.requestTranslation()
                }
            }
        } else {
            self.isRecognizing = true
        }
    }

    func cancelTasks() {
        renderTask?.cancel()
        renderTask = nil
    }

    var displayedOCRText: String {
        let raw = ocrResult?.fullText ?? ""
        guard compactWhitespace else { return raw }
        return raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    var primaryCopyTextForActiveTab: String? {
        switch activeTab {
        case .text:
            let text = displayedOCRText
            return text.isEmpty ? nil : text
        case .table:
            return ocrResult?.markdownTable
        case .translate:
            return translatedFullText.isEmpty ? nil : translatedFullText
        }
    }

    func runVisionIfNeeded() async {
        guard ocrResult == nil else { return }
        isRecognizing = true
        async let ocr = CaptureVisionService.recognizeText(in: baseImage)
        async let codes = CaptureVisionService.detectBarcodes(in: baseImage)
        let (ocrOut, codeOut) = await (ocr, codes)
        guard !Task.isCancelled else { return }
        ocrResult = ocrOut
        barcodes = codeOut
        isRecognizing = false

        if !ocrOut.fullText.isEmpty {
            direction = CaptureTranslateDirection.infer(for: ocrOut.fullText)
            if startWithTranslation {
                requestTranslation()
            }
        }
    }

    func requestTranslation() {
        guard let ocrResult, !ocrResult.lines.isEmpty else { return }
        translateError = nil
        isTranslating = true
        translateTrigger &+= 1
    }

    func applyTranslatedLines(_ pairs: [CaptureTranslatedLine]) {
        isTranslating = false
        translateError = nil
        translatedPairs = pairs
        translatedFullText = pairs.map(\.translatedText).joined(separator: "\n")

        renderTask?.cancel()
        let base = baseImage
        let scale = scaleFactor
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            let rendered = CaptureInPlaceTranslateRenderer.render(baseImage: base, lines: pairs, scaleFactor: scale)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, let rendered else { return }
                self.translatedImage = NSImage(
                    cgImage: rendered,
                    size: NSSize(width: CGFloat(rendered.width) / scale,
                                 height: CGFloat(rendered.height) / scale)
                )
            }
        }
    }
}

@MainActor
final class CaptureResultWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: CaptureResultViewModel?
    private var visionTask: Task<Void, Never>?

    func present(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        mode: CaptureResultInitialMode,
        precomputedSession: CaptureOCRSession? = nil,
        onCopyImage: @escaping (CGImage, CGFloat) -> Void
    ) {
        close()

        let vm = CaptureResultViewModel(
            cgImage: cgImage,
            scaleFactor: scaleFactor,
            mode: mode,
            precomputedSession: precomputedSession
        )
        self.viewModel = vm

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Bench · 截图识字与翻译"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.contentView = NSHostingView(rootView: CaptureResultWindowView(
            model: vm,
            onCopyTranslatedImage: { [weak vm] in
                guard let vm, let img = vm.translatedImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    onCopyImage(cgImage, scaleFactor)
                    return
                }
                onCopyImage(img, scaleFactor)
            },
            onClose: { [weak self] in self?.close() }
        ))
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        if precomputedSession == nil {
            visionTask = Task { @MainActor in
                await vm.runVisionIfNeeded()
            }
        }
    }

    func close() {
        visionTask?.cancel()
        visionTask = nil
        viewModel?.cancelTasks()
        viewModel = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        visionTask?.cancel()
        visionTask = nil
        viewModel?.cancelTasks()
        viewModel = nil
        window?.contentView = nil
        window = nil
    }
}

// MARK: - Bench-native SwiftUI result view

private struct CaptureResultWindowView: View {
    @ObservedObject var model: CaptureResultViewModel
    var onCopyTranslatedImage: () -> Void
    var onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(BenchTheme.stroke)

            HStack(spacing: 12) {
                leftImageCard
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                rightWorkspaceCard
                    .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(14)

            Divider().overlay(BenchTheme.stroke)
            footerBar
        }
        .frame(minWidth: 780, minHeight: 480)
        .background(BenchBackground())
        .modifier(OfflineTranslationBridgeModifier(model: model))
        .onExitCommand { onClose() }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Spacer().frame(width: 64)
            GlyphTile(symbol: "text.viewfinder", tint: BenchTheme.capture, size: 26, radius: 7)

            VStack(alignment: .leading, spacing: 1) {
                Text("截图识字与翻译")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                Text(headerSubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(BenchTheme.secondary)
            }

            Spacer()

            HStack(spacing: 2) {
                ForEach(CaptureResultTab.allCases) { tab in
                    if tab == .table && model.ocrResult?.markdownTable == nil && !model.isRecognizing {
                        EmptyView()
                    } else {
                        tabPill(tab)
                    }
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(BenchTheme.controlTrack)
            )
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private var headerSubtitle: String {
        if model.isRecognizing { return "正在本机离线识别文字与二维码…" }
        let lines = model.ocrResult?.lines.count ?? 0
        let chars = model.ocrResult?.fullText.count ?? 0
        let qr = model.barcodes.isEmpty ? "" : " · \(model.barcodes.count) 个二维码"
        return lines > 0 ? "已识别 \(lines) 行 · \(chars) 字\(qr)" : "未识别到文字\(qr)"
    }

    private func tabPill(_ tab: CaptureResultTab) -> some View {
        let active = model.activeTab == tab
        return Button {
            model.activeTab = tab
            if tab == .translate && model.translatedFullText.isEmpty && !model.isTranslating {
                model.requestTranslation()
            }
        } label: {
            HStack(spacing: 5) {
                Text(tab.rawValue)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                if tab == .translate && model.isTranslating {
                    ProgressView().controlSize(.mini)
                }
            }
            .foregroundStyle(active ? BenchTheme.text : BenchTheme.secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(scheme == .dark ? BenchTheme.panelDark : BenchTheme.panelLight)
                        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 2, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var leftImageCard: some View {
        GlassPanel(padding: 12, radius: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    InfoPill(
                        text: model.showInPlaceOverlay && model.translatedImage != nil && !model.isPeekingOriginal
                            ? "原位译图 · 按住看原图"
                            : "原始截图",
                        icon: model.showInPlaceOverlay && model.translatedImage != nil ? "character.bubble" : "photo",
                        tint: BenchTheme.capture
                    )
                    Spacer()
                    Button(model.imageZoomed ? "适应" : "放大") {
                        model.imageZoomed.toggle()
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))

                    if model.translatedImage != nil {
                        Toggle("原位覆盖", isOn: $model.showInPlaceOverlay)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11))
                        Button("复制译图") { onCopyTranslatedImage() }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }
                }

                let displayImg = (model.showInPlaceOverlay && !model.isPeekingOriginal)
                    ? (model.translatedImage ?? model.baseNSImage)
                    : model.baseNSImage

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(BenchTheme.controlTrack)

                    if model.imageZoomed {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: displayImg)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(
                                    width: max(420, displayImg.size.width * 1.4),
                                    height: max(300, displayImg.size.height * 1.4)
                                )
                                .padding(10)
                        }
                    } else {
                        Image(nsImage: displayImg)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(8)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if model.showInPlaceOverlay && model.translatedImage != nil {
                                            model.isPeekingOriginal = true
                                        }
                                    }
                                    .onEnded { _ in model.isPeekingOriginal = false }
                            )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !model.barcodes.isEmpty {
                    CaptureBarcodeStripView(barcodes: model.barcodes)
                }
            }
        }
    }

    private var rightWorkspaceCard: some View {
        GlassPanel(padding: 12, radius: 12) {
            VStack(alignment: .leading, spacing: 10) {
                switch model.activeTab {
                case .text: ocrTextWorkspace
                case .table: markdownTableWorkspace
                case .translate: translationWorkspace
                }
            }
        }
    }

    private var ocrTextWorkspace: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("离线识别原文")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                if model.isRecognizing { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("去空行", isOn: $model.compactWhitespace)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
                Button("复制文字") {
                    if !model.displayedOCRText.isEmpty {
                        CaptureBarcodeStripView.copyText(model.displayedOCRText, tip: "已复制识别文字")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                .disabled(model.displayedOCRText.isEmpty)
            }

            ScrollView {
                Text(model.displayedOCRText.isEmpty
                     ? (model.isRecognizing ? "正在本机离线识别…" : "选区内未检测到可识别的文字")
                     : model.displayedOCRText)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundStyle(model.displayedOCRText.isEmpty ? BenchTheme.tertiary : BenchTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(BenchTheme.controlTrack))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(BenchTheme.stroke, lineWidth: 0.8))
        }
    }

    private var markdownTableWorkspace: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Markdown 表格重建")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                Spacer()
                if let table = model.ocrResult?.markdownTable {
                    Button("复制 Markdown") {
                        CaptureBarcodeStripView.copyText(table, tip: "已复制 Markdown 表格")
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                }
            }

            ScrollView([.vertical, .horizontal]) {
                Text(model.ocrResult?.markdownTable ?? "未检测到多列对齐表格结构")
                    .font(BenchTheme.mono)
                    .lineSpacing(3)
                    .foregroundStyle(model.ocrResult?.markdownTable == nil ? BenchTheme.tertiary : BenchTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(BenchTheme.controlTrack))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(BenchTheme.stroke, lineWidth: 0.8))
        }
    }

    private var translationWorkspace: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    model.direction = (model.direction == .toChinese) ? .toEnglish : .toChinese
                    model.requestTranslation()
                } label: {
                    InfoPill(text: model.direction.shortLabel, icon: "arrow.left.arrow.right", tint: BenchTheme.capture)
                }
                .buttonStyle(.plain)
                .disabled(model.ocrResult?.lines.isEmpty ?? true)

                Toggle("双语对照", isOn: $model.showBilingualLines)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))

                Spacer()

                Button("重新翻译") { model.requestTranslation() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(model.ocrResult?.lines.isEmpty ?? true || model.isTranslating)

                Button("复制译文") {
                    if !model.translatedFullText.isEmpty {
                        CaptureBarcodeStripView.copyText(model.translatedFullText, tip: "已复制译文")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                .disabled(model.translatedFullText.isEmpty)
            }

            ScrollView {
                if let err = model.translateError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("离线翻译不可用", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(BenchTheme.warning)
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(BenchTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                } else if model.isTranslating {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在调用 Apple 原生离线翻译…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(BenchTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                } else if !model.isRecognizing && (model.ocrResult?.lines.isEmpty ?? true) {
                    Text("选区内未识别到可翻译的文字")
                        .font(.system(size: 13))
                        .foregroundStyle(BenchTheme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                } else if model.showBilingualLines && !model.translatedPairs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(model.translatedPairs.enumerated()), id: \.offset) { _, pair in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pair.original.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(BenchTheme.tertiary)
                                    .textSelection(.enabled)
                                Text(pair.translatedText)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(BenchTheme.text)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(BenchTheme.stroke).frame(height: 0.7)
                            }
                        }
                    }
                    .padding(12)
                } else {
                    Text(model.translatedFullText.isEmpty ? "点击「重新翻译」使用 macOS 15+ 原生离线翻译。" : model.translatedFullText)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(model.translatedFullText.isEmpty ? BenchTheme.tertiary : BenchTheme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(BenchTheme.controlTrack))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(BenchTheme.stroke, lineWidth: 0.8))
        }
    }

    private var footerBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                KeyCap(text: "⌘↩")
                Text("复制当前结果并关闭")
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.secondary)
            }
            HStack(spacing: 6) {
                KeyCap(text: "Esc")
                Text("关闭窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.secondary)
            }
            Spacer()
            Button("复制并关闭") {
                if let text = model.primaryCopyTextForActiveTab {
                    CaptureBarcodeStripView.copyText(text, tip: "已复制到剪贴板")
                    onClose()
                }
            }
            .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(model.primaryCopyTextForActiveTab == nil)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }
}

// MARK: - Shared Barcode Strip View (reused by both QuickOCR and Result Window)

struct CaptureBarcodeStripView: View {
    let barcodes: [CaptureBarcodeHit]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(barcodes) { hit in
                    HStack(spacing: 6) {
                        Image(systemName: hit.wifi != nil ? "wifi" : (hit.url != nil ? "link" : "qrcode"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(BenchTheme.capture)
                        if let wifi = hit.wifi {
                            Text("Wi-Fi: \(wifi.ssid)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                            if let pwd = wifi.password, !pwd.isEmpty {
                                Button("复制密码") { Self.copyText(pwd, tip: "已复制 Wi-Fi 密码") }
                                    .buttonStyle(GhostButtonStyle(compact: true))
                            }
                        } else if let url = hit.url {
                            Text(url.host ?? hit.payload)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(BenchTheme.text)
                                .lineLimit(1)
                            Button("打开") { NSWorkspace.shared.open(url) }
                                .buttonStyle(GhostButtonStyle(compact: true))
                            Button("复制") { Self.copyText(hit.payload, tip: "已复制链接") }
                                .buttonStyle(GhostButtonStyle(compact: true))
                        } else {
                            Text(hit.payload)
                                .font(.system(size: 11))
                                .foregroundStyle(BenchTheme.text)
                                .lineLimit(1)
                            Button("复制") { Self.copyText(hit.payload, tip: "已复制二维码内容") }
                                .buttonStyle(GhostButtonStyle(compact: true))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BenchTheme.controlTrack))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(BenchTheme.stroke, lineWidth: 0.8))
                }
            }
        }
    }

    static func copyText(_ text: String, tip: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: tip, icon: "doc.on.clipboard", tint: BenchTheme.capture)
        )
    }
}

// MARK: - macOS 15+ Apple native offline Translation bridge

private struct OfflineTranslationBridgeModifier: ViewModifier {
    @ObservedObject var model: CaptureResultViewModel

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(MacOS15TranslationRunner(model: model))
        } else {
            content
                .onAppear {
                    if model.translateTrigger > 0 {
                        model.isTranslating = false
                        model.translateError = "Apple 原生离线翻译需要 macOS 15 及以上系统。"
                    }
                }
                .onChange(of: model.translateTrigger) { _ in
                    model.isTranslating = false
                    model.translateError = "Apple 原生离线翻译需要 macOS 15 及以上系统。"
                }
        }
        #else
        content
            .onAppear {
                if model.translateTrigger > 0 {
                    model.isTranslating = false
                    model.translateError = "当前构建环境不支持 Apple Translation 框架。"
                }
            }
            .onChange(of: model.translateTrigger) { _ in
                model.isTranslating = false
                model.translateError = "当前构建环境不支持 Apple Translation 框架。"
            }
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct MacOS15TranslationRunner: ViewModifier {
    @ObservedObject var model: CaptureResultViewModel
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            // `initial: true` eliminates mount race when trigger increments before view appears.
            .onChange(of: model.translateTrigger, initial: true) { _, newValue in
                guard newValue > 0 else { return }
                startTranslation()
            }
            .translationTask(configuration) { session in
                await execute(with: session)
            }
    }

    private func startTranslation() {
        // Always respect user's chosen target language (never fight user on mixed ZH/EN screenshots).
        // Pass `source: nil` so Apple Translation handles mixed-language lines cleanly.
        let targetLang = Locale.Language(identifier: model.direction.targetIdentifier)
        if configuration == nil {
            configuration = TranslationSession.Configuration(source: nil, target: targetLang)
        } else {
            configuration?.source = nil
            configuration?.target = targetLang
            configuration?.invalidate()
        }
    }

    private func execute(with session: TranslationSession) async {
        let lines = await MainActor.run { model.ocrResult?.lines ?? [] }
        guard !lines.isEmpty else {
            await MainActor.run { model.isTranslating = false }
            return
        }
        do {
            try await session.prepareTranslation()
            guard !Task.isCancelled else { return }
            let requests = lines.enumerated().map { idx, line in
                TranslationSession.Request(sourceText: line.text, clientIdentifier: "\(idx)")
            }
            let responses = try await session.translations(from: requests)
            guard !Task.isCancelled else { return }
            var map: [Int: String] = [:]
            for resp in responses {
                if let idStr = resp.clientIdentifier, let idx = Int(idStr) {
                    map[idx] = resp.targetText
                }
            }
            let pairs = lines.enumerated().map { idx, line in
                CaptureTranslatedLine(original: line, translatedText: map[idx] ?? line.text)
            }
            await MainActor.run {
                model.applyTranslatedLines(pairs)
            }
        } catch is CancellationError {
            // Superseded by a newer direction toggle or window close — do NOT clobber state!
            return
        } catch {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                model.isTranslating = false
                model.translateError = "离线翻译失败（请确认已在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载对应离线语言包）：\(error.localizedDescription)"
            }
        }
    }
}
#endif
