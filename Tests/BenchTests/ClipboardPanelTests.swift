import AppKit
import Testing
@testable import Bench

@MainActor
struct ClipboardPanelTests {
    @Test func bareDigitsUseOnlyFiveSlotsAndIgnoreSearchAndModifiers() {
        for digit in 1...5 {
            #expect(ClipboardPanelModel.quickPasteIndex(characters: String(digit), modifiers: []) == digit - 1)
            #expect(ClipboardPanelModel.quickPasteIndex(characters: String(digit), modifiers: [.capsLock]) == digit - 1)
            #expect(ClipboardPanelModel.quickPasteIndex(characters: String(digit), modifiers: [.numericPad]) == digit - 1)
            #expect(ClipboardPanelModel.quickPasteIndex(characters: String(digit), modifiers: [], isSearching: true) == nil)
        }
        for input in ["0", "6", "9", "10", "p", ""] {
            #expect(ClipboardPanelModel.quickPasteIndex(characters: input, modifiers: []) == nil)
        }
        for flags: NSEvent.ModifierFlags in [.command, .shift, .option, .control, [.command, .shift], [.option, .command]] {
            #expect(ClipboardPanelModel.quickPasteIndex(characters: "1", modifiers: flags) == nil)
        }
    }

    @Test func keyboardNavigationSuppressesStationaryHoverUntilPointerMoves() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let model = ClipboardPanelModel(store: fixture.store)
        for n in 1...6 {
            fixture.store.add(ClipboardTestFixture.text("item \(n)", at: Date(timeIntervalSince1970: Double(n))))
        }

        let stationary = NSPoint(x: 320, y: 420)
        model.selectFirst(mouseLocation: stationary)
        #expect(!model.shouldAcceptHover(at: stationary))
        #expect(!model.shouldAcceptHover(at: NSPoint(x: 322, y: 421)))

        let moved = NSPoint(x: 330, y: 420)
        #expect(model.shouldAcceptHover(at: moved))
        #expect(model.shouldAcceptHover(at: moved))

        model.move(by: 1, mouseLocation: moved)
        let firstDown = model.selection
        #expect(firstDown == model.results[1].id)
        #expect(!model.shouldAcceptHover(at: moved))

        model.move(by: 1, mouseLocation: moved)
        model.move(by: 1, mouseLocation: moved)
        model.move(by: 1, mouseLocation: moved)
        #expect(model.selection == model.results[4].id)
        #expect(!model.shouldAcceptHover(at: NSPoint(x: 331, y: 422)))
        #expect(model.shouldAcceptHover(at: NSPoint(x: 340, y: 420)))
    }

    @Test func clipItemPlainTextVariantReflectsPayloadCapabilities() {
        let text = ClipItem(kind: .text, text: "hello", hash: "t")
        #expect(!text.supportsPlainTextVariant)
        #expect(text.plainTextActionTitle == nil)
        #expect(text.plainTextMenuTitle == nil)

        let image = ClipItem(kind: .image, text: "", imageFileName: "a.png", imageSize: "100x100", hash: "i")
        #expect(!image.supportsPlainTextVariant)
        #expect(image.plainTextActionTitle == nil)
        #expect(image.plainTextMenuTitle == nil)

        let rich = ClipItem(kind: .rich, text: "styled", html: "<b>styled</b>", hash: "r")
        #expect(rich.supportsPlainTextVariant)
        #expect(rich.plainTextActionTitle == "纯文本")
        #expect(rich.plainTextMenuTitle == "粘贴为纯文本")

        let files = ClipItem(kind: .files, text: "/tmp/a.txt", files: ["/tmp/a.txt"], hash: "f")
        #expect(files.supportsPlainTextVariant)
        #expect(files.plainTextActionTitle == "粘贴路径")
        #expect(files.plainTextMenuTitle == "粘贴文件路径")
    }

    @Test func quickPasteResolvesCurrentRowsWithoutChangingSelectionOrSearch() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let model = ClipboardPanelModel(store: fixture.store)
        for n in 1...7 {
            fixture.store.add(ClipboardTestFixture.text("match \(n)", at: Date(timeIntervalSince1970: Double(n))))
        }
        fixture.store.add(ClipboardTestFixture.text("excluded", at: Date(), pinned: true))
        model.query = "match"
        model.filter = .text
        model.selectFirst()
        let selection = model.selection
        let last = try #require(model.results.last)
        fixture.store.togglePin(last.id)
        #expect(model.quickPasteItem(at: 0)?.id == last.id)
        #expect(model.quickPasteItem(at: 4)?.text == "match 4")
        #expect(model.quickPasteItem(at: 5) == nil)
        #expect(model.selection == selection)
        #expect(model.query == "match")
        model.filter = .pinned
        #expect(model.quickPasteItem(at: 0)?.id == last.id)
        #expect(model.quickPasteItem(at: 1) == nil)
    }
}
