import Foundation
import Testing
@testable import Bench

@MainActor
struct ClipboardCapacityTests {
    private func withRoot(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BenchCapacity-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }
    private func records(_ n: Int, pins: Set<Int> = []) -> [ClipItem] {
        (0..<n).map { i in
            ClipItem(kind: .text, text: "fixture-\(i)", createdAt: Date(timeIntervalSince1970: Double(i+1)), pinned: pins.contains(i), hash: "id-\(i)")
        }
    }

    @Test func absentPreferenceDefaultsToFiftyAndEvictsOnlyOldestOnCapture() throws {
        try withRoot { dir in
            var writes: [Int] = []
            let store = ClipboardStore(root: dir, storedCapacity: nil, saveCapacity: { writes.append($0) }, retentionProvider: { 0 }, now: Date.init)
            #expect(store.historyLimit == 50)
            let list = records(51, pins: [0])
            for item in list { store.add(item) }
            #expect(store.items.count == 50)
            #expect(!store.items.contains { $0.id == list[1].id })
            #expect(store.items.last?.id == list[0].id)
            #expect(store.items.first?.id == list[50].id)
            #expect(writes.isEmpty)
            #expect(store.saveNow())
        }
    }

    @Test func upgradePreservesImplicitLegacyHistoryAndExplicitLimitSurvivesReload() throws {
        try withRoot { dir in
            let list = records(500, pins: [0, 1, 2, 3, 4]); let index = dir.appendingPathComponent("clipboard.json")
            try ClipboardTestFixture.saveIndex(list, root: dir)
            let bytes = try Data(contentsOf: index)
            var pref: Int?
            let s = ClipboardStore(root: dir, storedCapacity: nil, saveCapacity: { pref = $0 }, retentionProvider: { 0 }, now: Date.init)
            #expect(s.historyLimit == 500 && s.items.count == 500 && pref == 500)
            #expect(try Data(contentsOf: index) == bytes)
            let staleSnapshot = ClipboardPanelModel(store: s); #expect(staleSnapshot.results.count == 500)
            // Merely selecting and then cancelling a destructive change does not persist or remove anything.
            #expect(s.changeHistoryLimit(50) == .needsConfirmation(removing: 450))
            #expect(s.items.count == 500 && s.historyLimit == 500 && pref == 500)
            #expect(try Data(contentsOf: index) == bytes)
            #expect(s.changeHistoryLimit(50, allowRemovingPrevious: true) == .applied)
            let kept = Set((Array(list.prefix(5)) + Array(list.suffix(45))).map(\.id))
            #expect(Set(s.items.map(\.id)) == kept && s.pinnedCount == 5)
            #expect(staleSnapshot.results.count == 50 && pref == 50 && s.historyLimit == 50)
            let reloaded = ClipboardStore(root: dir, storedCapacity: pref, saveCapacity: { _ in }, retentionProvider: { 0 }, now: Date.init)
            #expect(reloaded.items.map(\.id) == s.items.map(\.id) && reloaded.historyLimit == 50)
            #expect(reloaded.changeHistoryLimit(100) == .applied && reloaded.items.count == 50)
        }
    }

    @Test func validExplicitLimitWinsAndExcessFavoritesAreProtected() throws {
        try withRoot { dir in
            let list = records(70, pins: Set(0..<60)); try ClipboardTestFixture.saveIndex(list, root: dir)
            var pref: Int? = 137
            let s = ClipboardStore(root: dir, storedCapacity: pref, saveCapacity: { pref = $0 }, retentionProvider: { 0 }, now: Date.init)
            #expect(s.historyLimit == 137 && s.items.count == 70)
            #expect(s.changeHistoryLimit(50) == .needsConfirmation(removing: 10))
            #expect(s.changeHistoryLimit(50, allowRemovingPrevious: true) == .applied)
            #expect(s.items.count == 60 && s.pinnedCount == 60 && pref == 50)
            #expect(s.changeHistoryLimit(500) == .applied && pref == 500)
            #expect(s.changeHistoryLimit(-1) == .failed && pref == 500)
        }
    }

    @Test func failedIndexWriteDoesNotCommitNewLimitOrDiscardPayloads() throws {
        try withRoot { dir in
            let s = ClipboardStore(root: dir, storedCapacity: 100, saveCapacity: { _ in Issue.record("Unexpected preference write") }, retentionProvider: { 0 }, now: Date.init)
            let list = records(60); for item in list { s.add(item) }
            #expect(s.saveNow())
            let index = dir.appendingPathComponent("clipboard.json")
            try FileManager.default.removeItem(at: index); try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
            #expect(s.changeHistoryLimit(50, allowRemovingPrevious: true) == .failed)
            #expect(s.persistenceError != nil && s.items.count == 60 && s.historyLimit == 100)
            #expect(Set(s.items.map(\.id)) == Set(list.map(\.id)))
            try FileManager.default.removeItem(at: index); #expect(s.saveNow())
        }
    }

    @Test func usageIncludesHTMLAndUpdatesAfterAddingRemovingOrClearingImages() throws {
        let f = try ClipboardTestFixture()
        defer { f.dispose() }
        #expect(f.store.storageBytes == 0)
        let html = "<b>本机测试</b>"; let rtf = Data([1, 2, 3]); let text = "test"
        f.store.add(ClipItem(kind: .rich, text: text, rtf: rtf, html: html, hash: "synthetic"))
        let expected = text.utf8.count + html.utf8.count + rtf.count
        #expect(f.store.storageBytes == expected && f.store.storageBytes == expected)
        f.captureImage(try ClipboardTestFixture.png()); #expect(f.store.storageBytes > expected)
        let image = try #require(f.store.items.first(where: { $0.kind == .image })); f.store.remove(image.id)
        #expect(f.store.saveNow() && f.store.storageBytes == expected)
        f.store.clearAll(); #expect(f.store.storageBytes == 0)
    }

    @Test func unreadableLegacyIndexIsNotMigratedOrOverwritten() throws {
        try withRoot { dir in
            let index = dir.appendingPathComponent("clipboard.json"); let bad = Data("not-json".utf8); try bad.write(to: index)
            let s = ClipboardStore(root: dir, storedCapacity: nil, saveCapacity: { _ in Issue.record("Unexpected migration") }, retentionProvider: { 30 }, now: Date.init)
            #expect(s.changeHistoryLimit(20, allowRemovingPrevious: true) == .failed)
            #expect(try Data(contentsOf: index) == bad)
        }
    }

    @Test func defaultStoreDoesNotExpireOldRecordsWithinCapacity() throws {
        try withRoot { dir in
            let now = Date(timeIntervalSince1970: 10_000_000)
            let ninetyDaysAgo = now.addingTimeInterval(-90 * 86_400)
            let old = ClipItem(kind: .text, text: "old-within-cap", createdAt: ninetyDaysAgo, pinned: false, hash: "old-1")
            try ClipboardTestFixture.saveIndex([old], root: dir)
            let store = ClipboardStore(root: dir, now: { now })
            store.prune()
            #expect(store.items.map(\.id) == [old.id])
        }
    }
}
