import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Smart paste target classifier (pure, unit-testable)

enum CapturePasteProjectionMode: Equatable, Sendable {
    case imageOnly
    case terminalFilePath
    case finderFileURL
}

enum CapturePasteTargetClassifier {
    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp-Preview",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "com.raphaelamorim.rio",
        "org.tabby",
        "dev.commandline.waveterm"
    ]

    static func projectionMode(forBundleID bundleID: String?, terminalPathEnabled: Bool) -> CapturePasteProjectionMode {
        guard let bundleID, !bundleID.isEmpty else { return .imageOnly }
        if bundleID == "com.apple.finder" {
            return .finderFileURL
        }
        if terminalPathEnabled && terminalBundleIDs.contains(bundleID) {
            return .terminalFilePath
        }
        return .imageOnly
    }
}

// MARK: - Dynamic clipboard projector for screenshots

/// Writes captured PNG images to the system pasteboard and dynamically adapts the pasteboard
/// representation when the user switches to a terminal (pasting a temporary PNG file path for
/// Claude Code / Codex) or Finder (pasting a file URL), while keeping clean image data for
/// chat and document apps. Automatically disarms as soon as the user copies anything else.
@MainActor
final class TerminalImagePasteboard {
    static let shared = TerminalImagePasteboard()

    private struct ActiveProjection {
        let pngData: Data
        let tiffData: Data?
        let fileURL: URL
        var lastWrittenChangeCount: Int
        var currentMode: CapturePasteProjectionMode
    }

    private var active: ActiveProjection?
    private var appObserver: NSObjectProtocol?

    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func writeCapturedImage(
        _ cgImage: CGImage,
        scaleFactor: CGFloat,
        terminalPathEnabled: Bool,
        preEncodedPNG: Data? = nil,
        existingFileURL: URL? = nil,
        onDidWriteCanonicalImage: (() -> Void)? = nil
    ) -> URL? {
        guard let pngData = preEncodedPNG ?? Self.encodePNG(cgImage: cgImage, scaleFactor: scaleFactor) else { return nil }
        guard let fileURL = existingFileURL ?? Self.stageTempPNG(data: pngData) else { return nil }
        let tiffData = NSImage(cgImage: cgImage, size: NSSize(
            width: CGFloat(cgImage.width) / max(1.0, scaleFactor),
            height: CGFloat(cgImage.height) / max(1.0, scaleFactor)
        )).tiffRepresentation

        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let initialMode = CapturePasteTargetClassifier.projectionMode(
            forBundleID: frontBundleID,
            terminalPathEnabled: terminalPathEnabled
        )

        var projection = ActiveProjection(
            pngData: pngData,
            tiffData: tiffData,
            fileURL: fileURL,
            lastWrittenChangeCount: 0,
            currentMode: .imageOnly
        )

        // Write canonical image data first (non-transient) and immediately notify Bench's
        // ClipboardMonitor so history records a durable .image entry with zero sleep races.
        let canonicalMode: CapturePasteProjectionMode = (initialMode == .finderFileURL) ? .imageOnly : initialMode
        apply(mode: canonicalMode, to: &projection, isReprojection: false)
        onDidWriteCanonicalImage?()

        // If Finder is already frontmost, project as transient fileURL immediately after history capture.
        if initialMode == .finderFileURL {
            apply(mode: .finderFileURL, to: &projection, isReprojection: true)
        }

        active = projection
        installAppObserverIfNeeded()
        return fileURL
    }

    func disarm() {
        active = nil
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
    }

    private func installAppObserverIfNeeded() {
        guard appObserver == nil else { return }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.handleFrontApplicationChanged(bundleID: bundleID)
            }
        }
    }

    private func handleFrontApplicationChanged(bundleID: String?) {
        guard var current = active else {
            disarm()
            return
        }
        guard NSPasteboard.general.changeCount == current.lastWrittenChangeCount else {
            disarm()
            return
        }
        guard FileManager.default.fileExists(atPath: current.fileURL.path) else {
            disarm()
            return
        }
        let targetMode = CapturePasteTargetClassifier.projectionMode(
            forBundleID: bundleID,
            terminalPathEnabled: Defaults.captureTerminalPathPaste
        )
        guard targetMode != current.currentMode else { return }
        apply(mode: targetMode, to: &current, isReprojection: true)
        active = current
    }

    private func apply(
        mode: CapturePasteProjectionMode,
        to projection: inout ActiveProjection,
        isReprojection: Bool
    ) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch mode {
        case .terminalFilePath:
            pb.setString(projection.fileURL.path, forType: .string)
            pb.setData(projection.pngData, forType: .png)
        case .finderFileURL:
            pb.writeObjects([projection.fileURL as NSURL])
        case .imageOnly:
            pb.setData(projection.pngData, forType: .png)
            if let tiff = projection.tiffData {
                pb.setData(tiff, forType: .tiff)
            }
        }
        if isReprojection {
            pb.setData(Data(), forType: Self.transientPasteboardType)
        }
        projection.currentMode = mode
        projection.lastWrittenChangeCount = pb.changeCount
    }

    static func encodePNG(cgImage: CGImage, scaleFactor: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let dpi = 72.0 * Double(max(1.0, scaleFactor))
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func stageTempPNG(data: Data) -> URL? {
        let outURL = CaptureTempVault.shared.makeFileURL(bucket: .paste, prefix: "Bench-Capture", ext: "png")
        do {
            try data.write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }
}
