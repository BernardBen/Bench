import AppKit
import Foundation
import Testing
@testable import Bench

@MainActor
struct ClipboardPasteboardTests {
    @Test func richPasteUsesDefaultAndExplicitPlainOverride() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let rtf = Data("{\\rtf1\\b styled}".utf8)
        let html = "<b>styled</b>"
        let item = ClipItem(kind: .rich, text: "styled", rtf: rtf, html: html, hash: "unused")
        for plainDefault in [false, true] {
            for forcePlain in [false, true] {
                ClipboardPasteboardWriter.write(item, store: fixture.store, to: fixture.board,
                                                forcePlain: forcePlain, plainByDefault: plainDefault)
                #expect(fixture.board.string(forType: .string) == "styled")
                if plainDefault || forcePlain {
                    #expect(fixture.board.data(forType: .rtf) == nil)
                    #expect(fixture.board.string(forType: .html) == nil)
                } else {
                    #expect(fixture.board.data(forType: .rtf) == rtf)
                    #expect(fixture.board.string(forType: .html) == html)
                }
            }
        }
    }

    @Test func imagePasteNeverStripsImageEvenWhenForcePlainIsRequested() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let item = try #require(fixture.store.items.first)
        let url = try #require(fixture.store.imageURL(for: item))
        let png = try Data(contentsOf: url)
        for plainDefault in [false, true] {
            for forcePlain in [false, true] {
                ClipboardPasteboardWriter.write(item, store: fixture.store, to: fixture.board,
                                                forcePlain: forcePlain, plainByDefault: plainDefault)
                #expect(fixture.board.data(forType: .png) == png)
                #expect(fixture.board.data(forType: .tiff) != nil)
                #expect(fixture.board.string(forType: .string) == nil)
            }
        }
    }

    @Test func filePastePreservesURLsWithTextDefaultUnlessExplicitlyOverridden() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let files = [fixture.root.appendingPathComponent("one.txt"), fixture.root.appendingPathComponent("two.txt")]
        for file in files { try Data("fixture".utf8).write(to: file) }
        let paths = files.map(\.path)
        let item = ClipItem(kind: .files, text: paths.joined(separator: "\n"), files: paths, hash: "files")
        for plainDefault in [false, true] {
            ClipboardPasteboardWriter.write(item, store: fixture.store, to: fixture.board,
                                            forcePlain: false, plainByDefault: plainDefault)
            let written = fixture.board.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
            #expect(written?.map(\.path) == paths)
            #expect(fixture.board.string(forType: .string) == item.text)
            fixture.monitor.poll()
            #expect(fixture.store.items.first?.kind == .files)
            #expect(fixture.store.items.first?.files == paths)
        }
        ClipboardPasteboardWriter.write(item, store: fixture.store, to: fixture.board,
                                        forcePlain: true, plainByDefault: true)
        #expect(fixture.board.string(forType: .string) == item.text)
        #expect(!(fixture.board.types ?? []).contains(.fileURL))
    }

    @Test func writingPlainTextClearsPreviousRichRepresentations() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.board.setString("<b>old</b>", forType: .html)
        let text = ClipboardTestFixture.text("new", at: Date())
        ClipboardPasteboardWriter.write(text, store: fixture.store, to: fixture.board,
                                        forcePlain: false, plainByDefault: false)
        #expect(fixture.board.string(forType: .string) == "new")
        #expect(fixture.board.string(forType: .html) == nil)
    }
}
