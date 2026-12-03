import AppKit
import Foundation
import Testing
@testable import Bench

// Every clipboard test owns a fresh directory and a named private pasteboard.
// None instantiate ClipboardModule, UI controllers, Defaults or the general board.
@MainActor
final class ClipboardTestFixture {
    let root: URL
    let board: NSPasteboard
    let store: ClipboardStore
    let monitor: ClipboardMonitor

    init(capacity: Int = 50, retentionDays: Int = 0,
         now: @escaping () -> Date = Date.init) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "BenchClipboardTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        board = NSPasteboard(name: NSPasteboard.Name("BenchClipboardTests.\(UUID().uuidString)"))
        store = ClipboardStore(root: root, capacity: capacity, retentionDays: retentionDays, now: now)
        monitor = ClipboardMonitor(store: store, pasteboard: board, schedulePoll: { _ in {} })
        monitor.onCapture = { [store] in store.add($0) }
        monitor.start() // Explicit lifetime, with no real timer or general pasteboard.
    }

    func dispose() {
        monitor.stop()
        monitor.onCapture = nil
        store.saveNow() // Cancels the debounce before deleting only this fixture's directory.
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }

    var imagesDirectory: URL { root.appendingPathComponent("clipboard-images", isDirectory: true) }

    func imageFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: imagesDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil)
    }

    func captureImage(_ data: Data) {
        board.clearContents()
        board.setData(data, forType: .png)
        monitor.poll()
    }

    static func png(red: CGFloat = 1) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<2 {
            for y in 0..<2 {
                rep.setColor(NSColor(deviceRed: red, green: 0.25, blue: 0.5, alpha: 1), atX: x, y: y)
            }
        }
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    static func text(_ value: String, at date: Date, pinned: Bool = false) -> ClipItem {
        ClipItem(kind: .text, text: value, createdAt: date, pinned: pinned,
                 hash: ClipboardStore.hash(value))
    }

    static func saveIndex(_ items: [ClipItem], root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(items).write(to: root.appendingPathComponent("clipboard.json"))
    }
}

@MainActor
struct ClipboardStoreTests {
    @Test func recapturedOldestSurvivesCapacityEvictionAndReload() throws {
        var now = Date(timeIntervalSince1970: 10_000)
        let fixture = try ClipboardTestFixture(capacity: 3, now: { now })
        defer { fixture.dispose() }
        let oldest = ClipboardTestFixture.text("oldest", at: now)
        fixture.store.add(oldest)
        now.addTimeInterval(1)
        fixture.store.add(ClipboardTestFixture.text("middle", at: now))
        now.addTimeInterval(1)
        fixture.store.add(ClipboardTestFixture.text("newest", at: now))
        now.addTimeInterval(1)
        fixture.store.add(ClipboardTestFixture.text("oldest", at: now))
        #expect(fixture.store.items.first?.id == oldest.id)
        #expect(fixture.store.filtered("", filter: .all).first?.id == oldest.id)
        now.addTimeInterval(1)
        fixture.store.add(ClipboardTestFixture.text("incoming", at: now))
        #expect(fixture.store.items.map(\.text) == ["incoming", "oldest", "newest"])
        #expect(fixture.store.saveNow())
        let reloaded = ClipboardStore(root: fixture.root, capacity: 3, retentionDays: 0, now: { now })
        #expect(reloaded.items.map(\.text) == ["incoming", "oldest", "newest"])
        #expect(reloaded.saveNow())
    }

    @Test func capacityAndRetentionKeepPinnedAndUseRecencyNotInsertionOrder() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let fixture = try ClipboardTestFixture(capacity: 2, retentionDays: 1, now: { now })
        defer { fixture.dispose() }
        let pinned = ClipboardTestFixture.text("pinned", at: now.addingTimeInterval(-200_000), pinned: true)
        let recent = ClipboardTestFixture.text("recent", at: now.addingTimeInterval(-10))
        let stale = ClipboardTestFixture.text("stale", at: now.addingTimeInterval(-100_000))
        fixture.store.add(recent)
        fixture.store.add(pinned)
        fixture.store.add(stale) // Inserted last, but still oldest eligible for eviction.
        #expect(Set(fixture.store.items.map(\.id)) == Set([pinned.id, recent.id]))
        fixture.store.prune()
        #expect(fixture.store.items.count == 2)
        #expect(fixture.store.filtered("", filter: .all).first?.id == pinned.id)
    }

    @Test func retentionExpiresUnpinnedRecordsAndUnpinningReappliesCapacity() throws {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let fixture = try ClipboardTestFixture(capacity: 2, retentionDays: 1, now: { now })
        defer { fixture.dispose() }
        let old = ClipboardTestFixture.text("old", at: now)
        let pinned = ClipboardTestFixture.text("pinned", at: now, pinned: true)
        fixture.store.add(old)
        fixture.store.add(pinned)
        now.addTimeInterval(2 * 86_400)
        fixture.store.prune()
        #expect(fixture.store.items.map(\.id) == [pinned.id])
        let second = ClipboardTestFixture.text("second", at: now, pinned: true)
        let third = ClipboardTestFixture.text("third", at: now.addingTimeInterval(1), pinned: true)
        fixture.store.add(second)
        fixture.store.add(third)
        #expect(fixture.store.items.count == 3) // Favorites may exceed capacity.
        fixture.store.togglePin(pinned.id)
        #expect(fixture.store.items.count == 2)
        #expect(!fixture.store.items.contains { $0.id == pinned.id })
    }

    @Test func imageCapacityEvictionCleansTheOldestPNGAfterSave() throws {
        let fixture = try ClipboardTestFixture(capacity: 1)
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let first = try #require(fixture.store.items.first)
        let url = try #require(fixture.store.imageURL(for: first))
        fixture.captureImage(try ClipboardTestFixture.png(red: 0.2))
        #expect(fixture.store.items.count == 1)
        #expect(fixture.store.items.first?.id != first.id)
        #expect(fixture.store.saveNow())
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try fixture.imageFiles().count == 1)
    }

    @Test func duplicateImageCaptureDoesNotLeakIncomingPNG() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let data = try ClipboardTestFixture.png()
        fixture.captureImage(data)
        let original = try #require(fixture.store.items.first)
        fixture.store.togglePin(original.id)
        for _ in 0..<8 { fixture.captureImage(data) }
        #expect(fixture.store.items.count == 1)
        #expect(fixture.store.items.first?.id == original.id)
        #expect(fixture.store.items.first?.pinned == true)
        let fileName = try #require(original.imageFileName)
        #expect(try fixture.imageFiles().map(\.lastPathComponent) == [fileName])
        #expect(fixture.store.image(for: original) != nil)
        // Re-adding a reference to the same file must not delete the retained image.
        fixture.store.add(original)
        #expect(fixture.store.image(for: original) != nil)
    }

    @Test func clearKeepingPinnedRemovesHistoryAndOrphansButPreservesPinnedImage() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let pinned = try #require(fixture.store.items.first)
        fixture.store.togglePin(pinned.id)
        fixture.captureImage(try ClipboardTestFixture.png(red: 0.1))
        // Simulate a PNG left by an interrupted earlier capture.
        let orphan = try #require(fixture.store.writeImage(try ClipboardTestFixture.png(red: 0.5)))
        #expect(try fixture.imageFiles().count == 3)
        fixture.store.clearAll(keepingPinned: true)
        #expect(fixture.store.items.map(\.id) == [pinned.id])
        #expect(fixture.store.image(for: pinned) != nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.imagesDirectory.appendingPathComponent(orphan.name).path))
        #expect(try fixture.imageFiles().count == 1)
        fixture.store.clearAll()
        #expect(fixture.store.items.isEmpty)
        #expect(fixture.store.lastCapturedID == nil)
        #expect(try fixture.imageFiles().isEmpty)
    }

    @Test func pruningAndEvictionDeleteOnlyUnreferencedImageFilesAfterSave() throws {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let fixture = try ClipboardTestFixture(capacity: 2, retentionDays: 1, now: { now })
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let image = try #require(fixture.store.items.first)
        let imageURL = try #require(fixture.store.imageURL(for: image))
        // A second record referencing the same file protects it from removal.
        var shared = image
        shared.id = UUID()
        shared.hash = "different-image-identity"
        shared.pinned = true
        fixture.store.add(shared)
        fixture.store.remove(image.id)
        #expect(fixture.store.saveNow())
        #expect(FileManager.default.fileExists(atPath: imageURL.path))
        fixture.store.togglePin(shared.id)
        now = image.createdAt.addingTimeInterval(2 * 86_400)
        fixture.store.prune()
        #expect(fixture.store.saveNow())
        #expect(fixture.store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: imageURL.path))
    }

    @Test func orphanSweepLeavesForeignFilesDirectoriesAndSymlinksUntouched() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        _ = try #require(fixture.store.writeImage(try ClipboardTestFixture.png()))
        let foreign = fixture.imagesDirectory.appendingPathComponent("notes.png")
        try Data("not owned".utf8).write(to: foreign)
        let directory = fixture.imagesDirectory.appendingPathComponent("\(UUID().uuidString).png", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outside = fixture.root.appendingPathComponent("outside.png")
        let contents = Data("outside image directory".utf8)
        try contents.write(to: outside)
        let link = fixture.imagesDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        fixture.store.clearAll()
        #expect(try Data(contentsOf: outside) == contents)
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(FileManager.default.fileExists(atPath: directory.path))
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(try fixture.imageFiles().count == 3)
        let unsafe = ClipItem(kind: .image, imageFileName: "../outside.png", hash: "unsafe")
        #expect(fixture.store.imageURL(for: unsafe) == nil)
    }

    @Test func corruptIndexDoesNotTriggerDestructiveSweepOrOverwrite() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        _ = try #require(fixture.store.writeImage(try ClipboardTestFixture.png()))
        #expect(fixture.store.saveNow())
        // Write another orphan after save, then corrupt the index before reopening.
        let orphan = try #require(fixture.store.writeImage(try ClipboardTestFixture.png()))
        let index = fixture.root.appendingPathComponent("clipboard.json")
        let corrupt = Data("{ broken index".utf8)
        try corrupt.write(to: index)
        let reloaded = ClipboardStore(root: fixture.root, retentionDays: 0)
        #expect(reloaded.persistenceError != nil)
        reloaded.clearAll()
        reloaded.prune()
        #expect(!reloaded.saveNow())
        #expect(!reloaded.add(ClipboardTestFixture.text("ignored", at: Date())))
        #expect(try Data(contentsOf: index) == corrupt)
        #expect(FileManager.default.fileExists(atPath: fixture.imagesDirectory.appendingPathComponent(orphan.name).path))
    }

    @Test func failedIndexSavePreservesImagesUntilRetrySucceeds() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let item = try #require(fixture.store.items.first)
        let url = try #require(fixture.store.imageURL(for: item))
        #expect(fixture.store.saveNow())
        let index = fixture.root.appendingPathComponent("clipboard.json")
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        fixture.store.clearAll()
        #expect(fixture.store.persistenceError != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.removeItem(at: index)
        #expect(fixture.store.saveNow())
        #expect(fixture.store.persistenceError == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func legacyRichHashesAreRecomputedBeforeDeduplication() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        #expect(fixture.store.saveNow())
        let original = ClipItem(kind: .rich, text: "same", rtf: Data([0xFF, 0x00]),
                                html: "<b>same</b>", hash: ClipboardStore.hash("same"))
        try ClipboardTestFixture.saveIndex([original], root: fixture.root)
        let reloaded = ClipboardStore(root: fixture.root, retentionDays: 0)
        #expect(reloaded.items.first?.hash != original.hash)
        reloaded.add(original)
        #expect(reloaded.items.count == 1)
        var alternate = original
        alternate.id = UUID()
        alternate.html = "<i>same</i>"
        reloaded.add(alternate)
        #expect(reloaded.items.count == 2)
        #expect(reloaded.saveNow())
    }
}
