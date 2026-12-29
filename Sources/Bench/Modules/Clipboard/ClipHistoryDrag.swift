import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension View {
    @MainActor @ViewBuilder
    func clipHistoryDrag(item: ClipItem, store: ClipboardStore) -> some View {
        if item.kind == .files, item.files.count > 1 {
            modifier(ClipFileGroupDrag(paths: item.files))
        } else {
            onDrag { ClipHistoryDrag.provider(for: item, store: store) }
        }
    }
}

enum ClipHistoryDrag {
    static let stagingDirectoryName = "BenchClipboardDrag"
    static let stagingMaxAge: TimeInterval = 7200

    static func defaultStagingDirectory(base: URL = FileManager.default.temporaryDirectory) -> URL {
        base.appendingPathComponent(stagingDirectoryName, isDirectory: true)
    }

    @MainActor
    static func provider(
        for item: ClipItem,
        store: ClipboardStore,
        stagingDirectory: URL = defaultStagingDirectory()
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        func register(_ type: UTType, _ bytes: Data) {
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { finish in
                finish(bytes, nil)
                return nil
            }
        }
        switch item.kind {
        case .rich, .text:
            if item.kind == .rich {
                if let rtf = item.rtf { register(.rtf, rtf) }
                if let html = item.html { register(.html, Data(html.utf8)) }
            }
            if !item.text.isEmpty {
                register(.utf8PlainText, Data(item.text.utf8))
                if let fileURL = stageTextFile(content: item.text, in: stagingDirectory) {
                    register(.fileURL, fileURL.dataRepresentation)
                    provider.suggestedName = fileURL.lastPathComponent
                }
            }
        case .image:
            // Snapshot the managed PNG into a real staged file + raw PNG bytes so both
            // file upload fields / Finder / terminals and image editors accept the drop.
            if let url = store.imageURL(for: item) {
                if let stagedURL = stageImageFile(from: url, in: stagingDirectory) {
                    register(.fileURL, stagedURL.dataRepresentation)
                    provider.suggestedName = stagedURL.lastPathComponent
                }
                if let bytes = try? Data(contentsOf: url) {
                    register(.png, bytes)
                    if provider.suggestedName == nil {
                        provider.suggestedName = "Clipboard.png"
                    }
                }
            }
        case .files:
            if let url = fileURLs(item.files).first {
                register(.fileURL, url.dataRepresentation)
                provider.suggestedName = url.lastPathComponent
            }
        }
        return provider
    }

    static func fileURLs(_ paths: [String]) -> [URL] {
        paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    }

    static func stageImageFile(
        from sourceURL: URL,
        in directory: URL = defaultStagingDirectory(),
        now: Date = Date()
    ) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneExpiredFiles(in: directory, now: now)

        let ext = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension.lowercased()
        let filename = "Bench-Image-\(timestampString(from: now)).\(ext)"
        let destination = uniqueURL(in: directory, filename: filename)
        do {
            try fm.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    static func stageTextFile(
        content: String,
        in directory: URL = defaultStagingDirectory(),
        now: Date = Date()
    ) -> URL? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneExpiredFiles(in: directory, now: now)

        let ext = isLikelyJSON(content) ? "json" : "txt"
        let prefix = sanitizedFilenamePrefix(from: content)
        let filename = "\(prefix)-\(timestampString(from: now)).\(ext)"
        let destination = uniqueURL(in: directory, filename: filename)
        do {
            try Data(content.utf8).write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }

    static func pruneExpiredFiles(
        in directory: URL = defaultStagingDirectory(),
        now: Date = Date(),
        maxAge: TimeInterval = stagingMaxAge
    ) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let cutoff = now.addingTimeInterval(-maxAge)
        for url in urls {
            if let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func isLikelyJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8) else {
            return false
        }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    static func sanitizedFilenamePrefix(from text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|.")
        let cleaned = firstLine
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "- "))
        let limited = String(cleaned.prefix(24)).trimmingCharacters(in: CharacterSet(charactersIn: "- "))
        return limited.isEmpty ? "Bench-Clip" : limited
    }

    private static func timestampString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }

    private static func uniqueURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(filename)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        for suffix in 2...99 {
            let next = directory.appendingPathComponent("\(base)-\(suffix).\(ext)")
            if !fm.fileExists(atPath: next.path) { return next }
        }
        return directory.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(6)).\(ext)")
    }
}

// macOS 15 SwiftUI onDrag exports one provider. A group of files needs
// separate dragging items so Finder and attachment fields receive every URL.
private struct ClipFileGroupDrag: ViewModifier {
    let paths: [String]
    @State private var anchor = ClipDragAnchor()

    func body(content: Content) -> some View {
        content.background(ClipDragAnchorView(anchor: anchor))
            .simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { _ in
                guard !anchor.dragging, let event = NSApp.currentEvent,
                      event.type == .leftMouseDragged, let window = anchor.window,
                      event.window === window else { return }
                let point = anchor.convert(event.locationInWindow, from: nil)
                let items = ClipHistoryDrag.fileURLs(paths).map { url in
                    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                    item.setDraggingFrame(NSRect(origin: point, size: NSSize(width: 32, height: 32)),
                                          contents: NSWorkspace.shared.icon(forFile: url.path))
                    return item
                }
                guard !items.isEmpty else { return }
                anchor.dragging = true
                anchor.beginDraggingSession(with: items, event: event, source: anchor).draggingFormation = .pile
            })
    }
}

private struct ClipDragAnchorView: NSViewRepresentable {
    let anchor: ClipDragAnchor
    func makeNSView(context: Context) -> ClipDragAnchor { anchor }
    func updateNSView(_ nsView: ClipDragAnchor, context: Context) {}
}

private final class ClipDragAnchor: NSView, NSDraggingSource {
    var dragging = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
    }
}
