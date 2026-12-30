import AppKit
import AVFoundation
import AVKit
import Foundation
import SwiftUI

// MARK: - Lark-style Screen Recording Result Preview Window

@MainActor
final class CaptureRecordingPreviewController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var activeTempURL: URL?
    private var activePlayer: AVPlayer?
    private var loopObserver: NSObjectProtocol?
    private var keyMonitor: Any?

    /// Writes a recorded video or GIF file to `pasteboard` strictly as a single file URL
    /// (zero raw image/GIF/TIFF representations) so Lark, WeChat, Finder, and browsers
    /// always paste it as a real video / animated GIF rather than a static 1-frame image.
    @discardableResult
    static func writeRecordingFile(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([url as NSURL])
    }

    func present(
        tempFileURL: URL,
        format: CaptureRecordingFormat,
        defaultSaveDirectory: URL
    ) {
        CaptureTempVault.shared.pruneSupersededDeferredFiles()
        close(deleteTemp: true)

        activeTempURL = tempFileURL
        let fileSizeBytes = (try? FileManager.default.attributesOfItem(atPath: tempFileURL.path)[.size] as? Int64) ?? 0
        let sizeText = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)

        let player: AVPlayer? = (format == .mp4) ? AVPlayer(url: tempFileURL) : nil
        activePlayer = player
        if let player, let item = player.currentItem {
            loopObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Bench · 录屏预览"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        let hostingView = NSHostingView(rootView: CaptureRecordingPreviewView(
            fileURL: tempFileURL,
            format: format,
            sizeText: sizeText,
            player: player,
            onCopy: { [weak self] in
                self?.copyAndDeferCleanup(url: tempFileURL, format: format)
            },
            onDownload: { [weak self] in
                self?.downloadToSaveLocation(tempURL: tempFileURL, format: format, defaultDir: defaultSaveDirectory)
            },
            onDiscard: { [weak self] in
                self?.close(deleteTemp: true)
            }
        ))
        hostingView.sizingOptions = []
        win.contentView = hostingView
        win.minSize = NSSize(width: 520, height: 380)
        win.setContentSize(NSSize(width: 680, height: 500))
        win.center()

        self.window = win
        installKeyMonitor(url: tempFileURL, format: format)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        player?.play()
    }

    private func installKeyMonitor(url: URL, format: CaptureRecordingFormat) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if flags == .command && (key == "c" || event.keyCode == 36 || event.keyCode == 76) {
                self.copyAndDeferCleanup(url: url, format: format)
                return nil
            }
            if event.keyCode == 53 { // Esc
                self.close(deleteTemp: true)
                return nil
            }
            return event
        }
    }

    func close(deleteTemp: Bool) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
            self.loopObserver = nil
        }
        activePlayer?.pause()
        activePlayer?.replaceCurrentItem(with: nil)
        activePlayer = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        if deleteTemp, let url = activeTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        activeTempURL = nil
    }

    func cleanupAllTempFiles() {
        close(deleteTemp: true)
        CaptureTempVault.shared.removeAllDeferredFiles()
    }

    func windowWillClose(_ notification: Notification) {
        close(deleteTemp: true)
    }

    private func copyAndDeferCleanup(url: URL, format: CaptureRecordingFormat) {
        TerminalImagePasteboard.shared.disarm()
        let pb = NSPasteboard.general
        Self.writeRecordingFile(url, to: pb)

        // Retain the staged recording file for 30 minutes (or until app quit) so chat/browser
        // apps finish async uploads and Clipboard History entries remain valid even after subsequent copies.
        CaptureTempVault.shared.registerTransientFile(url, retainFor: 1800)
        activeTempURL = nil
        close(deleteTemp: false)

        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(
                text: "已复制\(format.title)文件（可直接 ⌘V 粘贴到飞书/微信/访达）",
                icon: "doc.on.clipboard",
                tint: BenchTheme.success
            )
        )
    }

    private func downloadToSaveLocation(tempURL: URL, format: CaptureRecordingFormat, defaultDir: URL) {
        let panel = NSSavePanel()
        panel.title = "保存录屏"
        panel.nameFieldStringValue = tempURL.lastPathComponent
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        panel.directoryURL = defaultDir
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let dest = panel.url else { return }

        // Release AVPlayer's file handle before moving the staging MP4.
        activePlayer?.pause()
        activePlayer?.replaceCurrentItem(with: nil)

        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempURL, to: dest)
            activeTempURL = nil
            close(deleteTemp: false)
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "已保存到 \(dest.lastPathComponent)",
                    icon: "square.and.arrow.down",
                    tint: BenchTheme.success
                )
            )
        } catch {
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "保存录屏失败：\(error.localizedDescription)",
                    icon: "exclamationmark.triangle",
                    tint: BenchTheme.danger
                )
            )
        }
    }
}

// MARK: - SwiftUI Preview View

private struct CaptureRecordingPreviewView: View {
    let fileURL: URL
    let format: CaptureRecordingFormat
    let sizeText: String
    let player: AVPlayer?
    var onCopy: () -> Void
    var onDownload: () -> Void
    var onDiscard: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer().frame(width: 64)
                GlyphTile(symbol: "video.fill", tint: BenchTheme.capture, size: 24, radius: 7)
                Text("录屏预览")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                InfoPill(text: "\(format.title) · \(sizeText)", tint: BenchTheme.capture)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Divider().overlay(BenchTheme.stroke)

            ZStack {
                Color.black.opacity(0.92)
                if format == .mp4, let player {
                    AVPlayerViewRepresentable(player: player)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                } else {
                    AnimatedGIFImageRepresentable(url: fileURL)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(14)

            Divider().overlay(BenchTheme.stroke)

            HStack(spacing: 10) {
                Button("丢弃") { onDiscard() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                Spacer()
                Button("下载保存…") { onDownload() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                Button("复制 (⌘C)") { onCopy() }
                    .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                    .keyboardShortcut("c", modifiers: [.command])
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
        }
        .frame(minWidth: 520, minHeight: 380)
        .background(BenchBackground())
        .onExitCommand { onDiscard() }
    }
}

private struct AVPlayerViewRepresentable: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

private final class FittedGIFImageView: NSImageView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

private struct AnimatedGIFImageRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let iv = FittedGIFImageView()
        iv.animates = true
        iv.imageScaling = .scaleProportionallyDown
        iv.imageAlignment = .alignCenter
        iv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iv.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        iv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        iv.setContentHuggingPriority(.defaultLow, for: .vertical)
        iv.image = NSImage(contentsOf: url)
        return iv
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {}
}
