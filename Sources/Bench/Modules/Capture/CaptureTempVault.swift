import AppKit
import Foundation

/// Unified temporary storage vault for Capture staging files (recordings, GIF spool,
/// terminal pasteboard PNGs, and pin drag exports). Sweeps stale files on startup/stop
/// and tracks deferred pasteboard files without spawning long-lived polling loops.
@MainActor
final class CaptureTempVault {
    static let shared = CaptureTempVault()

    enum Bucket: String, CaseIterable {
        case recordings
        case spool
        case paste
        case pindrag
    }

    private struct DeferredFile {
        let url: URL
        let pasteboardChangeCount: Int?
        let expiresAt: Date?
    }

    private var deferredFiles: [DeferredFile] = []
    private var appObserver: NSObjectProtocol?

    private static let rootDirectory: URL = {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("BenchCaptureTemp", isDirectory: true)
    }()

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }()

    static func uniqueFilename(prefix: String, ext: String) -> String {
        let stamp = timestampFormatter.string(from: Date())
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(prefix)-\(stamp)-\(suffix).\(ext)"
    }

    func directory(for bucket: Bucket) -> URL {
        let dir = Self.rootDirectory.appendingPathComponent(bucket.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeFileURL(bucket: Bucket, prefix: String, ext: String) -> URL {
        directory(for: bucket).appendingPathComponent(Self.uniqueFilename(prefix: prefix, ext: ext))
    }

    /// Registers a staged file currently referenced by `NSPasteboard.general` so it is deleted
    /// cleanly as soon as the user copies something else or the app quits (zero polling timers).
    func registerDeferredPasteboardFile(_ url: URL, changeCount: Int) {
        pruneSupersededDeferredFiles()
        deferredFiles.append(DeferredFile(url: url, pasteboardChangeCount: changeCount, expiresAt: nil))
        installAppSwitchObserverIfNeeded()
    }

    /// Registers a non-pasteboard transient file (e.g. pin drag export) with a minimum grace
    /// window so target apps have ample time to read the dropped file before cleanup.
    func registerTransientFile(_ url: URL, retainFor seconds: TimeInterval = 60) {
        pruneSupersededDeferredFiles()
        deferredFiles.append(DeferredFile(
            url: url,
            pasteboardChangeCount: nil,
            expiresAt: Date().addingTimeInterval(max(5, seconds))
        ))
        installAppSwitchObserverIfNeeded()
    }

    func pruneSupersededDeferredFiles() {
        let currentCount = NSPasteboard.general.changeCount
        let now = Date()
        var remaining: [DeferredFile] = []
        for entry in deferredFiles {
            let shouldRemove: Bool
            if let expected = entry.pasteboardChangeCount {
                shouldRemove = (expected != currentCount)
            } else if let expiresAt = entry.expiresAt {
                shouldRemove = (now >= expiresAt)
            } else {
                shouldRemove = false
            }
            if shouldRemove {
                try? FileManager.default.removeItem(at: entry.url)
            } else {
                remaining.append(entry)
            }
        }
        deferredFiles = remaining
    }

    func removeAllDeferredFiles() {
        for entry in deferredFiles {
            try? FileManager.default.removeItem(at: entry.url)
        }
        deferredFiles.removeAll()
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
    }

    /// Sweeps stale files older than `maxAge` across all capture buckets (e.g. after crash).
    func sweepStaleFiles(maxAge: TimeInterval = 2 * 3600) {
        pruneSupersededDeferredFiles()
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-maxAge)
        let protectedURLs = Set(deferredFiles.map(\.url))

        for bucket in Bucket.allCases {
            let dir = Self.rootDirectory.appendingPathComponent(bucket.rawValue, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in files where !protectedURLs.contains(url) {
                if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   date < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    private func installAppSwitchObserverIfNeeded() {
        guard appObserver == nil else { return }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pruneSupersededDeferredFiles()
            }
        }
    }
}
