import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
final class CaptureModule: BaseModule {
    @Published var autoSnapEnabled: Bool {
        didSet {
            guard oldValue != autoSnapEnabled else { return }
            Defaults.captureAutoSnap = autoSnapEnabled
        }
    }

    @Published var terminalPathPasteEnabled: Bool {
        didSet {
            guard oldValue != terminalPathPasteEnabled else { return }
            Defaults.captureTerminalPathPaste = terminalPathPasteEnabled
        }
    }

    @Published var saveDirectory: String? {
        didSet {
            guard oldValue != saveDirectory else { return }
            Defaults.captureSaveDirectory = saveDirectory
        }
    }

    @Published var recordingFormat: CaptureRecordingFormat {
        didSet {
            guard oldValue != recordingFormat else { return }
            Defaults.captureRecordingFormat = recordingFormat.rawValue
        }
    }

    @Published var recordingSystemAudio: Bool {
        didSet {
            guard oldValue != recordingSystemAudio else { return }
            Defaults.captureRecordingSystemAudio = recordingSystemAudio
        }
    }

    @Published var recordingClickRipple: Bool {
        didSet {
            guard oldValue != recordingClickRipple else { return }
            Defaults.captureRecordingClickRipple = recordingClickRipple
        }
    }

    @Published var selectionTranslateEnabled: Bool {
        didSet {
            guard oldValue != selectionTranslateEnabled else { return }
            Defaults.captureSelectionTranslateEnabled = selectionTranslateEnabled
            reconcileSelectionTranslateHotKey()
        }
    }

    /// Optional hook wired by `AppModel` so Bench's ClipboardMonitor immediately ingests
    /// the canonical screenshot image before any Finder transient re-projection.
    var onDidWriteCanonicalImageToPasteboard: (() -> Void)?

    private let overlay = CaptureOverlayController()
    private let pinManager = CapturePinManager()
    private let resultWindow = CaptureResultWindowController()
    private let quickOCR = CaptureQuickOCRController()
    private let selectionTranslate = CaptureSelectionTranslateController()
    private let selectionTranslateHotKey = CaptureSelectionTranslateHotKey()
    private let recordingPreview = CaptureRecordingPreviewController()
    private var activeRecording: CaptureRecordingSession?
    private var activeLongShot: CaptureLongShotSession?
    private var captureTask: Task<Void, Never>?
    private var selectionTranslateTask: Task<Void, Never>?

    init(defaultEnabled: Bool = true) {
        self.autoSnapEnabled = Defaults.captureAutoSnap
        self.terminalPathPasteEnabled = Defaults.captureTerminalPathPaste
        self.saveDirectory = Defaults.captureSaveDirectory
        self.recordingFormat = CaptureRecordingFormat(rawValue: Defaults.captureRecordingFormat) ?? .mp4
        self.recordingSystemAudio = Defaults.captureRecordingSystemAudio
        self.recordingClickRipple = Defaults.captureRecordingClickRipple
        self.selectionTranslateEnabled = Defaults.captureSelectionTranslateEnabled
        super.init(id: .capture, defaultEnabled: defaultEnabled)
        wireOverlayCallbacks()
    }

    override var requiredPermissions: [PermissionKind] { [.screenRecording] }

    override func start() {
        guard isEnabled else { return }
        CaptureTempVault.shared.sweepStaleFiles()
        ShortcutCenter.shared.setCaptureModuleActive(true)
        reconcileSelectionTranslateHotKey()
        setStatus("就绪")
    }

    override func stop() {
        captureTask?.cancel()
        captureTask = nil
        selectionTranslateTask?.cancel()
        selectionTranslateTask = nil
        selectionTranslateHotKey.unregister()
        selectionTranslate.close()
        overlay.dismiss()
        activeRecording?.cancel()
        activeRecording = nil
        activeLongShot?.cancel()
        activeLongShot = nil
        pinManager.closeAll()
        resultWindow.close()
        quickOCR.close()
        recordingPreview.cleanupAllTempFiles()
        TerminalImagePasteboard.shared.disarm()
        CaptureTempVault.shared.removeAllDeferredFiles()
        ShortcutCenter.shared.setCaptureModuleActive(false)
        setStatus("已暂停")
    }

    private func reconcileSelectionTranslateHotKey() {
        if isEnabled && selectionTranslateEnabled {
            selectionTranslateHotKey.register { [weak self] in
                self?.triggerSelectionTranslate()
            }
        } else {
            selectionTranslateHotKey.unregister()
            selectionTranslate.close()
        }
    }

    func triggerSelectionTranslate() {
        guard isEnabled, selectionTranslateEnabled else { return }
        guard AXIsProcessTrusted() else {
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "划词翻译需要「辅助功能」权限，请在系统权限页开启",
                    icon: "hand.raised",
                    tint: BenchTheme.warning
                )
            )
            return
        }
        selectionTranslateTask?.cancel()
        selectionTranslateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let selected = await CaptureSelectedTextReader.readSelectedText(),
                  !Task.isCancelled else {
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(
                        text: "未检测到选中的文字，请先划选文本再按 ⌥T",
                        icon: "translate",
                        tint: BenchTheme.secondary
                    )
                )
                return
            }
            self.selectionTranslate.present(text: selected)
        }
    }

    func startRegionCapture() {
        guard isEnabled else { return }
        if overlay.isActive {
            overlay.dismiss()
            return
        }
        guard ScreenCaptureService.hasPermission() else {
            PermissionCenter.shared.request(.screenRecording)
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "请先在系统设置中授予「屏幕录制」权限",
                    icon: "rectangle.dashed.badge.record",
                    tint: BenchTheme.warning
                )
            )
            return
        }
        guard let screen = ScreenCaptureService.activeScreen() else { return }

        captureTask?.cancel()
        // Fast synchronous capture (~15ms) so hotkey feels instant and lag-free.
        if let immediate = ScreenCaptureService.captureDisplayImmediate(screen: screen) {
            overlay.present(
                snapshot: immediate,
                autoSnapEnabled: autoSnapEnabled,
                initialRecordingFormat: recordingFormat,
                initialRecordingAudio: recordingSystemAudio
            )
            return
        }

        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let frame = await ScreenCaptureService.captureDisplay(screen: screen),
                  !Task.isCancelled else { return }
            self.overlay.present(
                snapshot: frame,
                autoSnapEnabled: self.autoSnapEnabled,
                initialRecordingFormat: self.recordingFormat,
                initialRecordingAudio: self.recordingSystemAudio
            )
        }
    }

    var resolvedSaveDirectoryURL: URL {
        if let dir = saveDirectory, !dir.isEmpty, FileManager.default.fileExists(atPath: dir) {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return pictures.appendingPathComponent("Bench", isDirectory: true)
    }

    func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择保存目录"
        if panel.runModal() == .OK, let url = panel.url {
            saveDirectory = url.path
        }
    }

    private func wireOverlayCallbacks() {
        overlay.onCopyImage = { [weak self] image, scale in
            self?.handleCopyImage(image, scale: scale)
        }
        overlay.onSaveImage = { [weak self] image, scale in
            self?.handleSaveImage(image, scale: scale)
        }
        overlay.onPinImage = { [weak self] image, scale, screenRect in
            self?.pinImage(image, scale: scale, screenRect: screenRect)
        }
        overlay.onOCRImage = { [weak self] image, scale, screenRect in
            self?.presentQuickOCR(image, scale: scale, selectionScreenRect: screenRect)
        }
        overlay.onTranslateImage = { [weak self] image, scale, mode in
            self?.presentOCR(image, scale: scale, mode: mode)
        }
        overlay.onStartLongShot = { [weak self] screen, rect in
            self?.startLongShot(screen: screen, regionInScreenAppKit: rect)
        }
        overlay.onRecordingConfigChanged = { [weak self] format, audio in
            self?.recordingFormat = format
            self?.recordingSystemAudio = audio
        }
        overlay.onStartRecording = { [weak self] screen, rect, format, audio in
            self?.recordingFormat = format
            self?.recordingSystemAudio = audio
            self?.startRecording(screen: screen, regionInScreenAppKit: rect)
        }
        overlay.onColorCopied = { hex in
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "已复制色值 \(hex)",
                    icon: "eyedropper",
                    tint: BenchTheme.capture
                )
            )
        }
    }

    func pinImage(_ image: CGImage, scale: CGFloat, screenRect: NSRect? = nil) {
        pinManager.pin(
            cgImage: image,
            scaleFactor: scale,
            initialScreenFrame: screenRect,
            onCopy: { [weak self] img, s in self?.handleCopyImage(img, scale: s) },
            onOCR: { [weak self] img, anchorRect in
                self?.presentQuickOCR(img, scale: scale, selectionScreenRect: anchorRect)
            },
            onTranslate: { [weak self] img, s in
                self?.presentOCR(img, scale: s, mode: .translateInPlace)
            },
            onSave: { [weak self] img, s in self?.handleSaveImage(img, scale: s) }
        )
    }

    func presentQuickOCR(_ image: CGImage, scale: CGFloat, selectionScreenRect: NSRect) {
        quickOCR.present(cgImage: image, scaleFactor: scale, selectionScreenRect: selectionScreenRect) { [weak self] img, s, session in
            self?.presentOCR(img, scale: s, mode: .translateInPlace, precomputedSession: session)
        }
    }

    func presentOCR(
        _ image: CGImage,
        scale: CGFloat,
        mode: CaptureResultInitialMode,
        precomputedSession: CaptureOCRSession? = nil
    ) {
        resultWindow.present(
            cgImage: image,
            scaleFactor: scale,
            mode: mode,
            precomputedSession: precomputedSession
        ) { [weak self] img, s in
            self?.handleCopyImage(img, scale: s)
        }
    }

    func closeAllPins() {
        pinManager.closeAll()
    }

    func disableAllPinClickThrough() {
        pinManager.disableAllClickThrough()
    }

    var activePinCount: Int { pinManager.count }
    var hasClickThroughPins: Bool { pinManager.pins.contains { $0.isClickThrough } }
    var isRecordingActive: Bool { activeRecording != nil }
    var isLongShotActive: Bool { activeLongShot != nil }

    func finishActiveRecording() {
        activeRecording?.finish()
    }

    func cancelActiveRecording() {
        activeRecording?.cancel()
    }

    func finishActiveLongShot() {
        activeLongShot?.finish()
    }

    func cancelActiveLongShot() {
        activeLongShot?.cancel()
    }

    func startRecording(screen: NSScreen, regionInScreenAppKit: NSRect) {
        activeRecording?.cancel()
        activeLongShot?.cancel()
        activeLongShot = nil

        let activeFormat = recordingFormat
        let outURL = CaptureTempVault.shared.makeFileURL(
            bucket: .recordings,
            prefix: "Bench-Rec",
            ext: activeFormat.fileExtension
        )

        let options = CaptureRecordingOptions(
            format: activeFormat,
            fps: activeFormat == .mp4 ? 30 : 10,
            captureSystemAudio: recordingSystemAudio,
            showClickRipple: recordingClickRipple
        )

        weak var sessionRef: CaptureRecordingSession?
        let session = CaptureRecordingSession(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit,
            options: options,
            outputURL: outURL
        ) { [weak self] savedURL, errorMessage in
            guard let self else { return }
            if self.activeRecording === sessionRef {
                self.activeRecording = nil
            }
            if let errorMessage {
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(text: errorMessage, icon: "exclamationmark.triangle", tint: BenchTheme.danger)
                )
            }
            guard let savedURL else { return }
            self.recordingPreview.present(
                tempFileURL: savedURL,
                format: activeFormat,
                defaultSaveDirectory: self.resolvedSaveDirectoryURL
            )
        }
        sessionRef = session
        activeRecording = session

        Task { @MainActor [weak self] in
            let ok = await session.start()
            guard let self, !ok, self.activeRecording === session else { return }
            self.activeRecording = nil
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(text: "启动录屏失败，请检查屏幕录制权限", icon: "exclamationmark.triangle", tint: BenchTheme.danger)
            )
        }
    }

    func startLongShot(screen: NSScreen, regionInScreenAppKit: NSRect) {
        activeLongShot?.cancel()
        activeRecording?.cancel()
        activeRecording = nil

        weak var sessionRef: CaptureLongShotSession?
        let session = CaptureLongShotSession(
            screen: screen,
            regionInScreenAppKit: regionInScreenAppKit
        ) { [weak self] stitched, scale, errorMessage in
            guard let self else { return }
            if self.activeLongShot === sessionRef {
                self.activeLongShot = nil
            }
            if let errorMessage {
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(text: errorMessage, icon: "exclamationmark.triangle", tint: BenchTheme.danger)
                )
            }
            guard let stitched else { return }
            self.handleCopyImage(stitched, scale: scale)
        }
        sessionRef = session
        activeLongShot = session

        Task { @MainActor [weak self] in
            let ok = await session.start()
            guard let self, !ok, self.activeLongShot === session else { return }
            self.activeLongShot = nil
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(text: "启动长截图失败，请检查屏幕录制权限", icon: "exclamationmark.triangle", tint: BenchTheme.danger)
            )
        }
    }

    private func handleCopyImage(_ image: CGImage, scale: CGFloat) {
        _ = TerminalImagePasteboard.shared.writeCapturedImage(
            image,
            scaleFactor: scale,
            terminalPathEnabled: terminalPathPasteEnabled,
            onDidWriteCanonicalImage: onDidWriteCanonicalImageToPasteboard
        )
        let tip = terminalPathPasteEnabled
            ? "已复制截图（终端粘贴自动转为路径）"
            : "已复制截图到剪贴板"
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: tip, icon: "viewfinder", tint: BenchTheme.capture)
        )
    }

    private func handleSaveImage(_ image: CGImage, scale: CGFloat) {
        guard let data = TerminalImagePasteboard.encodePNG(cgImage: image, scaleFactor: scale) else {
            return
        }
        let dir = resolvedSaveDirectoryURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let filename = CaptureTempVault.uniqueFilename(prefix: "Bench", ext: "png")
            let url = dir.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            _ = TerminalImagePasteboard.shared.writeCapturedImage(
                image,
                scaleFactor: scale,
                terminalPathEnabled: terminalPathPasteEnabled,
                preEncodedPNG: data,
                existingFileURL: url,
                onDidWriteCanonicalImage: onDidWriteCanonicalImageToPasteboard
            )
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "已保存至 \(url.lastPathComponent)",
                    icon: "square.and.arrow.down",
                    tint: BenchTheme.success
                )
            )
        } catch {
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "保存截图失败",
                    icon: "exclamationmark.triangle",
                    tint: BenchTheme.danger
                )
            )
        }
    }
}
