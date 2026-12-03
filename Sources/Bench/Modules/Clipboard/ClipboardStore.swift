import Foundation
import SwiftUI
import AppKit
import CryptoKit

// MARK: - Model

enum ClipKind: String, Codable, CaseIterable {
    case text
    case rich
    case image
    case files

    var title: String {
        switch self {
        case .text: return "文本"
        case .rich: return "富文本"
        case .image: return "图片"
        case .files: return "文件"
        }
    }

    var icon: String {
        switch self {
        case .text: return "text.alignleft"
        case .rich: return "textformat"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        }
    }

    var tint: Color {
        switch self {
        case .text: return BenchTheme.accent
        case .rich: return Color.adaptive(light: 0x5B6FD6, dark: 0x8F9FF5)
        case .image: return Color.adaptive(light: 0x2685A6, dark: 0x5AC3E0)
        case .files: return BenchTheme.mouse
        }
    }
}

struct ClipItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: ClipKind
    var text: String = ""
    var rtf: Data?
    var html: String?
    var imageFileName: String?
    var imageSize: String?
    var files: [String] = []
    var sourceBundleID: String?
    var sourceName: String?
    var createdAt: Date = Date()
    var pinned: Bool = false
    var hash: String

    var title: String {
        switch kind {
        case .image:
            return imageSize ?? "图片"
        case .files:
            if files.count == 1 { return (files[0] as NSString).lastPathComponent }
            return "\(files.count) 个文件"
        default:
            let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return firstLine.isEmpty ? "空文本" : firstLine
        }
    }

    var detail: String {
        switch kind {
        case .image:
            return "图片"
        case .files:
            return files.map { ($0 as NSString).lastPathComponent }.joined(separator: "、")
        case .rich:
            return text.replacingOccurrences(of: "\n", with: " ")
        case .text:
            return text.replacingOccurrences(of: "\n", with: " ")
        }
    }

    var byteSize: Int {
        text.utf8.count + (rtf?.count ?? 0) + (html?.utf8.count ?? 0) + files.reduce(0) { $0 + $1.utf8.count }
    }

    var supportsPlainTextVariant: Bool {
        kind == .rich || kind == .files
    }

    var plainTextActionTitle: String? {
        switch kind {
        case .rich: return "纯文本"
        case .files: return "粘贴路径"
        case .text, .image: return nil
        }
    }

    var plainTextMenuTitle: String? {
        switch kind {
        case .rich: return "粘贴为纯文本"
        case .files: return "粘贴文件路径"
        case .text, .image: return nil
        }
    }
}

struct ClipFilter: Hashable {
    enum Kind: String, CaseIterable {
        case all = "全部"
        case text = "文本"
        case image = "图片"
        case files = "文件"
        case pinned = "收藏"
    }
    var kind: Kind = .all
}

// MARK: - Store

@MainActor
final class ClipboardStore: ObservableObject {
    @Published private(set) var items: [ClipItem] = [] {
        didSet { itemsRevision &+= 1; byteCountCache = nil }
    }
    private(set) var itemsRevision: UInt64 = 0
    @Published private(set) var lastCapturedID: UUID?
    @Published private(set) var persistenceError: String?
    @Published private(set) var historyLimit = ClipboardCapacity.defaultLimit
    private var byteCountCache: Int?

    private let indexURL: URL
    private let imagesDir: URL
    private let saveCapacity: (Int) -> Void
    private let retentionDays: () -> Int
    private let now: () -> Date
    private var indexIsReadable = true
    private var saveWorkItem: DispatchWorkItem?

    convenience init() {
        self.init(root: BenchPaths.support, storedCapacity: Defaults.storedClipboardCapacity,
                  saveCapacity: Defaults.saveClipboardCapacity,
                  retentionProvider: { 0 }, now: Date.init)
    }

    // An explicit root and values never consult the user's paths or settings.
    convenience init(root: URL, capacity: Int = ClipboardCapacity.defaultLimit, retentionDays: Int = 0,
                     now: @escaping () -> Date = Date.init) {
        self.init(root: root, storedCapacity: max(1, capacity), saveCapacity: { _ in },
                  retentionProvider: { retentionDays }, now: now)
    }

    init(root: URL, storedCapacity: Int?, saveCapacity: @escaping (Int) -> Void,
         retentionProvider: @escaping () -> Int, now: @escaping () -> Date) {
        indexURL = root.appendingPathComponent("clipboard.json")
        imagesDir = root.appendingPathComponent("clipboard-images", isDirectory: true)
        self.saveCapacity = saveCapacity
        retentionDays = retentionProvider
        self.now = now
        load()
        historyLimit = ClipboardCapacity.initialLimit(stored: storedCapacity, loadedCount: items.count)
        if indexIsReadable {
            if storedCapacity == nil && historyLimit != ClipboardCapacity.defaultLimit { saveCapacity(historyLimit) }
            prune()
        }
    }

    var pinnedCount: Int { items.filter(\.pinned).count }
    var imageCount: Int { items.filter { $0.kind == .image }.count }
    var fileCount: Int { items.filter { $0.kind == .files }.count }

    var storageBytes: Int {
        if let cached = byteCountCache { return cached }
        let imageBytes = (try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: [.fileSizeKey]))?
            .reduce(0) { sum, url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sum + size
            } ?? 0
        let total = items.reduce(0) { $0 + $1.byteSize } + imageBytes
        byteCountCache = total
        return total
    }

    func imageURL(for item: ClipItem) -> URL? {
        guard let name = item.imageFileName, Self.isManagedImageName(name),
              !imagesDirectoryIsSymbolicLink else { return nil }
        let url = imagesDir.appendingPathComponent(name)
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        return url
    }

    func image(for item: ClipItem) -> NSImage? {
        guard let url = imageURL(for: item) else { return nil }
        return NSImage(contentsOf: url)
    }

    func filtered(_ query: String, filter: ClipFilter.Kind) -> [ClipItem] {
        // The store maintains recency order on load and capture. Filtering and
        // partitioning preserve that order; there is no need to sort on display.
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if filter == .all && lower.isEmpty && !items.contains(where: \.pinned) { return items }
        var pinned: [ClipItem] = [], others: [ClipItem] = []
        for item in items {
            switch filter {
            case .pinned where !item.pinned: continue
            case .text where item.kind != .text && item.kind != .rich: continue
            case .image where item.kind != .image: continue
            case .files where item.kind != .files: continue
            default: break
            }
            if !lower.isEmpty && !item.text.lowercased().contains(lower)
                && !item.files.joined(separator: " ").lowercased().contains(lower)
                && !(item.sourceName ?? "").lowercased().contains(lower) { continue }
            if item.pinned { pinned.append(item) } else { others.append(item) }
        }
        return pinned.isEmpty ? others : pinned + others
    }

    @discardableResult
    func add(_ incoming: ClipItem) -> Bool {
        guard indexIsReadable else { return false }
        let item = Self.withCurrentHash(incoming)
        var captured = item
        var updated = items
        let duplicate = updated.firstIndex { $0.hash == item.hash && $0.kind == item.kind }
        if let duplicate {
            captured = updated.remove(at: duplicate) // Keep identity, favorite and original PNG.
            captured.createdAt = now()
            captured.sourceName = item.sourceName
            captured.sourceBundleID = item.sourceBundleID
        }
        // A capture can have an older timestamp. Insert into the existing order
        // rather than sorting the whole list twice, then publish only once.
        var lo = 0, hi = updated.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if Self.moreRecent(updated[mid], captured) { lo = mid + 1 } else { hi = mid }
        }
        updated.insert(captured, at: lo)
        Self.trim(&updated, to: historyLimit)
        items = updated
        lastCapturedID = items.contains(where: { $0.id == captured.id }) ? captured.id : nil
        if duplicate != nil { removeImageIfUnreferenced(item) }
        scheduleSave()
        return true
    }

    func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var updated = items
        updated[index].pinned.toggle()
        Self.trim(&updated, to: historyLimit)
        items = updated
        if !updated.contains(where: { $0.id == lastCapturedID }) { lastCapturedID = nil }
        scheduleSave()
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        if lastCapturedID == id { lastCapturedID = nil }
        scheduleSave()
    }

    func clearAll(keepingPinned: Bool = false) {
        guard indexIsReadable else { return }
        items.removeAll { !keepingPinned || !$0.pinned }
        if !items.contains(where: { $0.id == lastCapturedID }) { lastCapturedID = nil }
        // Commit the new references before removing files, including old orphan PNGs.
        saveNow()
    }

    func prune() {
        guard indexIsReadable else { return }
        let retention = retentionDays()
        var kept = items
        if retention > 0 {
            let cutoff = now().addingTimeInterval(-Double(retention) * 86_400)
            kept.removeAll { !$0.pinned && $0.createdAt < cutoff }
        }
        Self.trim(&kept, to: historyLimit)
        guard kept.count != items.count else { return } // Do not rewrite an unchanged index on startup/hourly prune.
        items = kept
        if !kept.contains(where: { $0.id == lastCapturedID }) { lastCapturedID = nil }
        scheduleSave()
    }

    private func sortByRecency() {
        items.sort(by: Self.moreRecent)
    }

    /// Only a user-confirmed change may discard existing entries. Write a new
    /// index atomically before touching favorites, preferences, or managed files.
    func changeHistoryLimit(_ proposed: Int, allowRemovingPrevious: Bool = false) -> ClipboardCapacityChange {
        guard indexIsReadable, ClipboardCapacity.inputRange.contains(proposed) else { return .failed }
        guard proposed != historyLimit else { return .applied }
        var kept = items
        Self.trim(&kept, to: proposed)
        let removing = items.count - kept.count
        if removing > 0 {
            guard allowRemovingPrevious else { return .needsConfirmation(removing: removing) }
            guard writeIndex(kept) else { return .failed }
            saveWorkItem?.cancel(); saveWorkItem = nil
            items = kept
            if !kept.contains(where: { $0.id == lastCapturedID }) { lastCapturedID = nil }
        }
        historyLimit = proposed
        saveCapacity(proposed)
        if removing > 0 { sweepOrphanImages() }
        return .applied
    }

    private static func moreRecent(_ lhs: ClipItem, _ rhs: ClipItem) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// Input is already newest first. Keep every pin and the newest ordinary
    /// entries that still fit. Pins may legitimately exceed the limit by themselves.
    private static func trim(_ ordered: inout [ClipItem], to limit: Int) {
        guard ordered.count > limit else { return }
        let favoriteCount = ordered.reduce(0) { $0 + ($1.pinned ? 1 : 0) }
        var ordinarySlots = max(0, limit - favoriteCount)
        ordered.removeAll { item in
            if item.pinned { return false }
            guard ordinarySlots > 0 else { return true }
            ordinarySlots -= 1
            return false
        }
    }

    private static func isManagedImageName(_ name: String) -> Bool {
        guard name.hasSuffix(".png") else { return false }
        return UUID(uuidString: String(name.dropLast(4))) != nil
    }

    private var imagesDirectoryIsSymbolicLink: Bool {
        (try? imagesDir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func removeImageIfUnreferenced(_ item: ClipItem) {
        guard let name = item.imageFileName,
              !items.contains(where: { $0.imageFileName == name }),
              let url = imageURL(for: item) else { return }
        try? FileManager.default.removeItem(at: url)
        byteCountCache = nil
    }

    private func sweepOrphanImages() {
        guard indexIsReadable, !imagesDirectoryIsSymbolicLink else { return }
        let referenced = Set(items.compactMap(\.imageFileName))
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: imagesDir, includingPropertiesForKeys: Array(keys)) else { return }
        for url in files where Self.isManagedImageName(url.lastPathComponent)
            && !referenced.contains(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            do {
                try FileManager.default.removeItem(at: url)
                byteCountCache = nil
            } catch {
                persistenceError = error.localizedDescription
            }
        }
    }

    // MARK: Persistence

    private func load() {
        do {
            let data = try Data(contentsOf: indexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = try decoder.decode([ClipItem].self, from: data).map(Self.withCurrentHash)
            sortByRecency()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new store has no index yet.
        } catch {
            indexIsReadable = false
            persistenceError = error.localizedDescription
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.saveNow() }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    @discardableResult
    func saveNow() -> Bool {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard indexIsReadable, writeIndex(items) else { return false }
        sweepOrphanImages()
        return true
    }

    private func writeIndex(_ snapshot: [ClipItem]) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: indexURL, options: .atomic)
            if persistenceError != nil { persistenceError = nil }
            return true
        } catch {
            persistenceError = error.localizedDescription
            return false
        }
    }

    func writeImage(_ data: Data) -> (name: String, size: String)? {
        guard indexIsReadable, !imagesDirectoryIsSymbolicLink,
              let image = NSImage(data: data) else { return nil }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let name = "\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            try png.write(to: imagesDir.appendingPathComponent(name), options: .atomic)
            byteCountCache = nil
            return (name, "\(Int(image.size.width)) × \(Int(image.size.height))")
        } catch {
            persistenceError = error.localizedDescription
            return nil
        }
    }
}

// MARK: - Monitor

@MainActor
final class ClipboardMonitor {
    var onCapture: ((ClipItem) -> Void)?

    private let store: ClipboardStore
    private let pasteboard: NSPasteboard
    private let sourceApplication: () -> (bundleID: String?, name: String?)
    private let ignoredApplications: () -> [String]
    typealias PollScheduler = (@escaping @MainActor () -> Void) -> (() -> Void)
    private let schedulePoll: PollScheduler
    private var cancelPolling: (() -> Void)?
    private var generation: UInt64 = 0
    private var lastChangeCount: Int
    private(set) var isRunning = false

    private let concealedTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
        NSPasteboard.PasteboardType("com.agilebits.onepassword"),
        NSPasteboard.PasteboardType("com.typeit4me.clipping"),
        NSPasteboard.PasteboardType("Pasteboard generator type")
    ]

    convenience init(store: ClipboardStore) {
        self.init(store: store, pasteboard: .general, sourceApplication: {
            let front = NSWorkspace.shared.frontmostApplication
            return (front?.bundleIdentifier, front?.localizedName)
        }, ignoredApplications: { Defaults.clipboardIgnoreApps })
    }

    // Supplying a private board does not read the general board, workspace or Defaults.
    init(store: ClipboardStore, pasteboard: NSPasteboard,
         sourceApplication: @escaping () -> (bundleID: String?, name: String?) = { (nil, nil) },
         ignoredApplications: @escaping () -> [String] = { [] },
         schedulePoll: PollScheduler? = nil) {
        self.store = store
        self.pasteboard = pasteboard
        self.sourceApplication = sourceApplication
        self.ignoredApplications = ignoredApplications
        self.schedulePoll = schedulePoll ?? Self.scheduleTimer
        lastChangeCount = pasteboard.changeCount
    }

    private let ignoredBundles: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.1password.safari",
        "com.bitwarden.desktop",
        "com.dashlane.dashlane",
        "me.proton.pass",
        "org.keepassxc.keepassxc"
    ]

    func start() {
        guard !isRunning else { return }
        generation &+= 1
        let session = generation
        isRunning = true
        lastChangeCount = pasteboard.changeCount
        let cancellation = schedulePoll { [weak self] in
            guard let self, self.isRunning, self.generation == session else { return }
            self.poll()
        }
        // An injected scheduler may run synchronously; a callback can stop the
        // monitor before its cancellation handle has been returned.
        if isRunning && generation == session { cancelPolling = cancellation }
        else { cancellation() }
    }

    func stop() {
        isRunning = false
        generation &+= 1
        let cancel = cancelPolling
        cancelPolling = nil
        cancel?()
    }

    deinit { cancelPolling?() }

    private static func scheduleTimer(_ callback: @escaping @MainActor () -> Void) -> (() -> Void) {
        let timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { _ in
            Task { @MainActor in callback() }
        }
        timer.tolerance = 0.12
        return { timer.invalidate() }
    }

    // Call only after every representation has been written. Later external changes
    // are never suppressed, even when they arrive within the next polling interval.
    func markOwnWrite() {
        lastChangeCount = pasteboard.changeCount
    }

    func poll() {
        guard isRunning, pasteboard.changeCount != lastChangeCount else { return }
        let session = generation
        lastChangeCount = pasteboard.changeCount
        guard let item = captureItem(from: pasteboard, session: session),
              isRunning, generation == session else { return }
        onCapture?(item)
    }

    private func captureItem(from pasteboard: NSPasteboard, session: UInt64) -> ClipItem? {
        let types = Set(pasteboard.types ?? [])
        guard !types.isEmpty else { return nil }
        if types.contains(where: { concealedTypes.contains($0) }) { return nil }

        let front = sourceApplication()
        let bundleID = front.bundleID
        if let bundleID, ignoredBundles.contains(bundleID) { return nil }
        if let bundleID, ignoredApplications().contains(bundleID) { return nil }
        guard isRunning, generation == session else { return nil }

        let source = front.name
        var item: ClipItem?

        if types.contains(.fileURL) {
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty {
                let joined = paths.joined(separator: "|")
                item = ClipItem(
                    kind: .files,
                    text: paths.joined(separator: "\n"),
                    files: paths,
                    sourceBundleID: bundleID,
                    sourceName: source,
                    hash: ClipboardStore.hash(joined)
                )
            }
        }

        if item == nil, types.contains(.tiff) || types.contains(.png) {
            if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
               data.count < 20_000_000 {
                let hash = ClipboardStore.hash(data)
                if let stored = store.writeImage(data) {
                    item = ClipItem(
                        kind: .image,
                        text: "",
                        imageFileName: stored.name,
                        imageSize: stored.size,
                        sourceBundleID: bundleID,
                        sourceName: source,
                        hash: hash
                    )
                }
            }
        }

        if item == nil {
            let rtf = types.contains(.rtf) ? pasteboard.data(forType: .rtf) : nil
            let html = types.contains(.html) ? pasteboard.string(forType: .html) : nil
            let text = pasteboard.string(forType: .string) ?? ""
            if !text.isEmpty || rtf != nil || html != nil {
                let rich = rtf != nil || html != nil
                item = ClipItem(
                    kind: rich ? .rich : .text,
                    text: text,
                    rtf: rtf,
                    html: html,
                    sourceBundleID: bundleID,
                    sourceName: source,
                    hash: rich ? ClipboardStore.richHash(text: text, rtf: rtf, html: html) : ClipboardStore.hash(text)
                )
            }
        }

        if item?.text.count ?? 0 > 2_000_000 { return nil }
        return item
    }
}


extension ClipboardStore {
    private static func withCurrentHash(_ original: ClipItem) -> ClipItem {
        var item = original
        if item.kind == .rich {
            item.hash = richHash(text: item.text, rtf: item.rtf, html: item.html)
        }
        return item
    }

    static func richHash(text: String, rtf: Data?, html: String?) -> String {
        // Presence and fixed-width lengths make field boundaries unambiguous;
        // binary RTF and HTML-only entries retain their entire payload identity.
        var payload = Data("Bench.rich.v1".utf8)
        for field in [Optional(Data(text.utf8)), rtf, html.map { Data($0.utf8) }] {
            guard let field else {
                payload.append(0)
                continue
            }
            payload.append(1)
            var length = UInt64(field.count).bigEndian
            withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
            payload.append(field)
        }
        return hash(payload)
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
