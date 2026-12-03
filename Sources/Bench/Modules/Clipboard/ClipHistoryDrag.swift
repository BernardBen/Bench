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
    @MainActor
    static func provider(for item: ClipItem, store: ClipboardStore) -> NSItemProvider {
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
            if !item.text.isEmpty { register(.utf8PlainText, Data(item.text.utf8)) }
        case .image:
            // Snapshot the managed PNG when dragging starts so history cleanup
            // during the drag doesn't invalidate the destination's request.
            if let url = store.imageURL(for: item), let bytes = try? Data(contentsOf: url) {
                register(.png, bytes)
                provider.suggestedName = "Clipboard.png"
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
