import Foundation
import Testing
@testable import Bench

@MainActor
struct ClipboardPanelSnapshotTests {
    @Test func fiveHundredRowsShareOneOrderingForHoverNavigationAndQuickPaste() throws {
        let fixture = try ClipboardTestFixture(capacity: 500)
        defer { fixture.dispose() }
        let model = ClipboardPanelModel(store: fixture.store)
        // Exactly 1,600,000 bytes of synthetic text. Rows have distinct dates;
        // checking against the generator's order is independent of store.filtered.
        let padding = String(repeating: "x", count: 3_196)
        let records = (0..<500).map { index in
            let tag = String(format: "%04d", index)
            return ClipItem(kind: .text, text: padding + tag,
                            createdAt: Date(timeIntervalSince1970: Double(index)),
                            pinned: index.isMultiple(of: 11), hash: tag)
        }
        for item in records { fixture.store.add(item) }
        let newest = records.reversed()
        let expected = (newest.filter(\.pinned) + newest.filter { !$0.pinned }).map(\.id)
        let first = model.snapshot
        #expect(first.items.map(\.id) == expected)
        #expect(first.items.reduce(0) { $0 + $1.text.utf8.count } == 1_600_000)

        for (index, id) in expected.enumerated() {
            model.selection = id  // Hover selects without changing the query or order.
            model.resetSelection()
            #expect(model.selectedItem?.id == id)
            #expect(first.offset(of: id) == index)
            #expect(model.results[index].id == id)
            #expect(first.quickPasteNumber(for: id) == (index < 5 ? index + 1 : nil))
            #expect(model.quickPasteItem(at: index % 5)?.id == expected[index % 5])
            model.move(by: 1)
            #expect(model.selection == expected[min(index + 1, expected.count - 1)])
            #expect(model.snapshot === first)
        }
        model.move(by: Int.min)
        #expect(model.selection == expected.first)
        model.move(by: Int.max)
        #expect(model.selection == expected.last)
        #expect(model.quickPasteItem(at: -1) == nil)
        #expect(model.quickPasteItem(at: 5) == nil)
        model.selectFirst()
        #expect(model.snapshot === first)
    }

    @Test func pinCaptureRecaptureAndRemovalInvalidateImmediatelyWhileKeepingIdentity() throws {
        let fixture = try ClipboardTestFixture(now: { Date(timeIntervalSince1970: 100) })
        defer { fixture.dispose() }
        let store = fixture.store
        let model = ClipboardPanelModel(store: store)
        let a = ClipboardTestFixture.text("a", at: Date(timeIntervalSince1970: 1))
        let b = ClipboardTestFixture.text("b", at: Date(timeIntervalSince1970: 2))
        let c = ClipboardTestFixture.text("c", at: Date(timeIntervalSince1970: 3))
        for item in [a, b, c] { store.add(item) }
        let initial = model.snapshot
        model.selection = b.id
        store.togglePin(a.id)
        #expect(model.quickPasteItem(at: 0)?.id == a.id) // Before a view can reconcile.
        let pinned = model.snapshot
        #expect(pinned !== initial)
        #expect(pinned.items.map(\.id) == [a.id, c.id, b.id])
        #expect(initial.items.map(\.id) == [c.id, b.id, a.id])
        #expect(initial.items.last?.pinned == false)
        model.resetSelection()
        #expect(model.selection == b.id)

        let d = ClipboardTestFixture.text("d", at: Date(timeIntervalSince1970: 4))
        store.add(d)
        let added = model.snapshot
        #expect(added !== pinned)
        #expect(added.items.map(\.id) == [a.id, d.id, c.id, b.id])
        var recapture = b
        recapture.id = UUID()
        recapture.sourceName = "Second source"
        store.add(recapture)
        let moved = model.snapshot
        #expect(moved !== added)
        #expect(moved.items.map(\.id) == [a.id, b.id, d.id, c.id])
        #expect(model.selectedItem?.sourceName == "Second source")
        #expect(added.items.last?.sourceName == nil)
        model.move(by: 1)
        #expect(model.selection == d.id)
        #expect(model.snapshot === moved)

        store.remove(d.id)
        #expect(model.selectedItem?.id == a.id) // Return/preview fall back even before reset.
        model.resetSelection()
        #expect(model.selection == a.id)
        #expect(model.snapshot !== moved)
        #expect(model.results.map(\.id) == [a.id, b.id, c.id])
        model.filter = .pinned
        let favorites = model.snapshot
        #expect(favorites.items.map(\.id) == [a.id])
        store.togglePin(a.id)
        model.resetSelection()
        #expect(model.snapshot !== favorites)
        #expect(model.selection == nil)
        #expect(model.quickPasteItem(at: 0) == nil)
        model.filter = .all
        store.clearAll()
        #expect(model.results.isEmpty)
        #expect(model.selectedItem == nil)
    }

    @Test func searchUsesFullPayloadFilesAndSourceAcrossQueryAndFilterChanges() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let model = ClipboardPanelModel(store: fixture.store)
        let prefix = String(repeating: "z", count: ClipboardPanelText.previewLimit + 1)
        let text = prefix + " Résumé TAIL"
        let rtf = Data(#"{\rtf1 long clip}"#.utf8), html = "<i>\(text)</i>"
        let rich = ClipItem(kind: .rich, text: text, rtf: rtf, html: html,
                            createdAt: Date(timeIntervalSince1970: 2), hash: "rich")
        let files = ClipItem(kind: .files, files: ["/fixture/a", "/fixture/b"],
                             createdAt: Date(timeIntervalSince1970: 3), hash: "files")
        let image = ClipItem(kind: .image, sourceName: "Source APP", pinned: true, hash: "image")
        for item in [rich, files, image] { fixture.store.add(item) }
        let all = model.snapshot
        model.query = "  RÉSUMÉ tail\n"
        model.filter = .text
        model.resetSelection()
        let tailHit = model.snapshot
        #expect(tailHit !== all)
        #expect(tailHit.items.map(\.id) == [rich.id])
        let selected = try #require(model.selectedItem)
        #expect(selected.text == text)
        #expect(selected.rtf == rtf)
        #expect(selected.html == html)
        #expect(model.quickPasteItem(at: 0) == selected)
        #expect(ClipboardPanelText.preview(selected.text).isTruncated)
        let display = ClipboardPanelText.title(for: selected)
        #expect(!display.contains("TAIL"))
        #expect(display.count == ClipboardPanelText.titleLimit + 1)

        model.query = "résumé MISSING"
        #expect(model.snapshot !== tailHit)
        #expect(model.results.isEmpty)
        model.query = "a /fixture/b" // Existing search joins paths with one space.
        #expect(model.results.isEmpty) // Still filtering for text/rich.
        let textOnly = model.snapshot
        model.filter = .files
        #expect(model.snapshot !== textOnly)
        #expect(model.results.map(\.id) == [files.id])
        #expect(model.selectedItem?.files == files.files)
        model.query = "app"
        model.filter = .image
        #expect(model.results.map(\.id) == [image.id])
        model.filter = .pinned
        #expect(model.quickPasteItem(at: 0)?.id == image.id)
        model.query = "   \n"
        model.filter = .all
        #expect(model.results.map(\.id) == [image.id, files.id, rich.id])
        #expect(model.snapshot !== all) // Only the current search is cached.
    }

    @Test func displayLimitsRespectGraphemesFirstLinesAndExactBoundaries() {
        let family = "👩‍👩‍👧‍👦"
        let title = String(repeating: family, count: ClipboardPanelText.titleLimit)
        func label(_ text: String) -> String {
            ClipboardPanelText.title(for: ClipItem(kind: .text, text: text, hash: "fixture"))
        }
        #expect(label("") == "空文本")
        #expect(label("\nnext") == "空文本")
        #expect(label("first\nsecond") == "first")
        #expect(label(title) == title)
        #expect(label(title + "\nsecond") == title)
        #expect(label(title + family) == title + "…")
        let exact = String(repeating: family, count: ClipboardPanelText.previewLimit)
        let full = ClipboardPanelText.preview(exact)
        #expect(full.text == exact)
        #expect(!full.isTruncated)
        let truncated = ClipboardPanelText.preview(exact + family)
        #expect(truncated.text == exact)
        #expect(truncated.isTruncated)
    }
}
