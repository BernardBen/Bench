import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Bench

@MainActor
struct ClipHistoryDragTests {
    private func load(_ type: UTType, from provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    @Test func richDragPreservesEveryCapturedRepresentation() async throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let text = "Résumé 🐈"
        let html = "<em>Résumé 🐈</em>"
        let rtf = Data(#"{\rtf1\i Example}"#.utf8)
        let item = ClipItem(kind: .rich, text: text, rtf: rtf, html: html, hash: "fixture")
        let provider = ClipHistoryDrag.provider(for: item, store: fixture.store)
        #expect(try await load(.rtf, from: provider) == rtf)
        #expect(try await load(.html, from: provider) == Data(html.utf8))
        #expect(try await load(.utf8PlainText, from: provider) == Data(text.utf8))
        let plain = ClipItem(kind: .text, text: text, hash: "fixture")
        let plainProvider = ClipHistoryDrag.provider(for: plain, store: fixture.store)
        #expect(plainProvider.registeredTypeIdentifiers == [UTType.utf8PlainText.identifier, UTType.fileURL.identifier])
        let plainFileData = try await load(.fileURL, from: plainProvider)
        let plainFileURL = try #require(URL(dataRepresentation: plainFileData, relativeTo: nil))
        #expect(plainFileURL.pathExtension == "txt")
        #expect((try? String(contentsOf: plainFileURL, encoding: .utf8)) == text)
    }

    @Test func imageDragRetainsManagedBytesAfterHistoryDeletion() async throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.captureImage(try ClipboardTestFixture.png())
        let item = try #require(fixture.store.items.first)
        let url = try #require(fixture.store.imageURL(for: item))
        let expected = try Data(contentsOf: url)
        let provider = ClipHistoryDrag.provider(for: item, store: fixture.store)
        fixture.store.clearAll()
        #expect(try await load(.png, from: provider) == expected)
        let stagedFileData = try await load(.fileURL, from: provider)
        let stagedFileURL = try #require(URL(dataRepresentation: stagedFileData, relativeTo: nil))
        #expect(stagedFileURL.pathExtension == "png")
        #expect(try Data(contentsOf: stagedFileURL) == expected)
    }

    @Test func fileDragUsesURLsAndPreservesGroupOrder() async throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let urls = ["one #.txt", "二.txt"].map { fixture.root.appendingPathComponent($0) }
        for url in urls { try Data().write(to: url) }
        let item = ClipItem(kind: .files, files: [urls[0].path], hash: "fixture")
        let provider = ClipHistoryDrag.provider(for: item, store: fixture.store)
        let bytes = try await load(.fileURL, from: provider)
        #expect(URL(dataRepresentation: bytes, relativeTo: nil) == urls[0])
        #expect(ClipHistoryDrag.fileURLs(urls.map(\.path)) == urls)
    }
}
