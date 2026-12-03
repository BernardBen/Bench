import Foundation

/// One immutable ordering for a particular search and store generation. ClipItem's
/// payloads retain their normal value semantics; these aren't shortened display items.
final class ClipboardPanelSnapshot {
    struct Key: Equatable {
        let revision: UInt64
        let query: String
        let filter: ClipFilter.Kind
    }

    static let quickPasteSlots = 0..<5

    let key: Key
    let items: [ClipItem]
    private let offsets: [UUID: Int]

    init(key: Key, items: [ClipItem]) {
        self.key = key
        self.items = items
        // Preserve the old first-match behavior even for a hand-edited history with
        // duplicate IDs. The lazy sequence doesn't allocate a parallel array of tuples.
        offsets = Dictionary(items.indices.lazy.map { (items[$0].id, $0) },
                             uniquingKeysWith: { first, _ in first })
    }

    func offset(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return offsets[id]
    }

    func selectedItem(for id: UUID?) -> ClipItem? {
        guard let offset = offset(of: id) else { return items.first }
        return items[offset]
    }

    func quickPasteNumber(for id: UUID) -> Int? {
        guard let offset = offsets[id], Self.quickPasteSlots.contains(offset) else { return nil }
        return offset + 1
    }

    func quickPasteItem(at index: Int) -> ClipItem? {
        guard Self.quickPasteSlots.contains(index), items.indices.contains(index) else { return nil }
        return items[index]
    }
}

/// Only presentation strings are bounded. Search, selection, paste, copy, and drag
/// use the original ClipItem, including text/formatting beyond either display limit.
enum ClipboardPanelText {
    static let titleLimit = 160
    static let previewLimit = 2_048

    static func title(for item: ClipItem) -> String {
        guard item.kind == .text || item.kind == .rich else { return item.title }
        let line = item.text.prefix(titleLimit).prefix { !$0.isNewline }
        guard !line.isEmpty else { return "空文本" }
        if line.endIndex != item.text.endIndex, !item.text[line.endIndex].isNewline {
            return String(line) + "…"
        }
        return String(line)
    }

    static func preview(_ text: String) -> (text: String, isTruncated: Bool) {
        // A Character boundary, without walking the entire string to get its count.
        guard let end = text.index(text.startIndex, offsetBy: previewLimit, limitedBy: text.endIndex),
              end != text.endIndex else { return (text, false) }
        return (String(text[..<end]), true)
    }
}
