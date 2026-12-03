import AppKit
import Foundation
import Testing
@testable import Bench

@MainActor
struct ClipboardMonitorTests {
    @Test func stoppedMonitorDoesNotCaptureLaterChanges() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.monitor.stop()
        fixture.board.clearContents()
        fixture.board.setString("copied after stop", forType: .string)
        fixture.monitor.poll()
        #expect(fixture.store.items.isEmpty)
    }

    @Test func stoppedAndPreviousSessionCallbacksCannotReadOrCapture() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        var callbacks: [@MainActor () -> Void] = []
        var cancellations = 0
        var sourceReads = 0
        let monitor = ClipboardMonitor(
            store: fixture.store, pasteboard: fixture.board,
            sourceApplication: { sourceReads += 1; return ("com.fixture", "Fixture") },
            schedulePoll: { callback in
                callbacks.append(callback)
                return { cancellations += 1 }
            })
        monitor.onCapture = { fixture.store.add($0) }
        monitor.start()
        monitor.start()
        #expect(callbacks.count == 1)
        monitor.stop()
        monitor.stop()
        #expect(cancellations == 1)
        fixture.board.clearContents()
        fixture.board.setString("disabled", forType: .string)
        callbacks[0]()
        monitor.poll()
        #expect(sourceReads == 0)
        #expect(fixture.store.items.isEmpty)

        monitor.start() // Current board is baseline, not retroactively captured.
        fixture.board.clearContents()
        fixture.board.setString("new session", forType: .string)
        callbacks[0]() // Old callback must not consume current session's changeCount.
        #expect(sourceReads == 0)
        #expect(fixture.store.items.isEmpty)
        callbacks[1]()
        #expect(sourceReads == 1)
        #expect(fixture.store.items.map(\.text) == ["new session"])
        monitor.stop()
    }

    @Test func stoppedMonitorDoesNotWriteAnImageBeforeIgnoringItsCapture() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.monitor.stop()
        fixture.captureImage(try ClipboardTestFixture.png())
        #expect(fixture.store.items.isEmpty)
        #expect(try fixture.imageFiles().isEmpty)
    }

    @Test func reentrantStopDuringMetadataResolutionPreventsDiskWriteAndCallback() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        var monitor: ClipboardMonitor!
        monitor = ClipboardMonitor(store: fixture.store, pasteboard: fixture.board,
                                   sourceApplication: { monitor.stop(); return (nil, nil) },
                                   schedulePoll: { _ in {} })
        var captures = 0
        monitor.onCapture = { _ in captures += 1 }
        monitor.start()
        fixture.board.clearContents()
        fixture.board.setData(try ClipboardTestFixture.png(), forType: .png)
        monitor.poll()
        #expect(captures == 0)
        #expect(!monitor.isRunning)
        #expect(try fixture.imageFiles().isEmpty)
        monitor = nil
    }

    @Test func ownCompletedWriteIsIgnoredButImmediateExternalCopyIsCaptured() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        let own = ClipItem(kind: .rich, text: "own", rtf: Data("{\\rtf1 own}".utf8),
                           html: "<b>own</b>", hash: "unused")
        ClipboardPasteboardWriter.write(own, store: fixture.store, to: fixture.board,
                                        forcePlain: false, plainByDefault: false)
        fixture.monitor.markOwnWrite()
        fixture.monitor.poll()
        #expect(fixture.store.items.isEmpty)

        // No sleep: an external copy inside the old 1.2-second window must survive.
        fixture.board.clearContents()
        fixture.board.setString("external", forType: .string)
        fixture.monitor.poll()
        #expect(fixture.store.items.map(\.text) == ["external"])
        let first = fixture.store.lastCapturedID
        fixture.monitor.poll()
        #expect(fixture.store.lastCapturedID == first)
        #expect(fixture.store.items.count == 1)
    }

    @Test func immediateExternalCopyBeforeFirstPollAfterOwnWriteIsCaptured() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        fixture.board.clearContents()
        fixture.board.setString("own", forType: .string)
        fixture.monitor.markOwnWrite()
        fixture.board.clearContents()
        fixture.board.setString("external", forType: .string)
        fixture.monitor.poll()
        #expect(fixture.store.items.map(\.text) == ["external"])
    }

    @Test func completeRichPayloadDistinguishesStylesHTMLAndBinaryRTF() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        var captures: [ClipItem] = []
        fixture.monitor.onCapture = {
            captures.append($0)
            fixture.store.add($0)
        }
        let payloads: [(String?, Data?, String?)] = [
            ("same", Data("{\\rtf1\\b same}".utf8), "<b>same</b>"),
            ("same", Data("{\\rtf1\\i same}".utf8), "<b>same</b>"),
            ("same", Data("{\\rtf1\\b same}".utf8), "<i>same</i>"),
            ("different", Data("{\\rtf1\\b same}".utf8), "<b>same</b>"),
            (nil, nil, "<b>HTML-only</b>"),
            (nil, nil, "<i>HTML-only</i>"),
            (nil, Data([0xFF, 0x00, 0x01]), nil),
            (nil, Data([0xFF, 0x00, 0x02]), nil)
        ]
        for (text, rtf, html) in payloads + [payloads[0]] {
            fixture.board.clearContents()
            if let text { fixture.board.setString(text, forType: .string) }
            if let rtf { fixture.board.setData(rtf, forType: .rtf) }
            if let html { fixture.board.setString(html, forType: .html) }
            fixture.monitor.poll()
        }
        #expect(captures.count == payloads.count + 1)
        #expect(Set(captures.map(\.hash)).count == payloads.count)
        #expect(captures.first?.hash == captures.last?.hash)
        #expect(fixture.store.items.count == payloads.count)
        #expect(fixture.store.items.allSatisfy { $0.kind == .rich })
    }

    @Test func richPayloadIdentityHasUnambiguousFieldBoundariesAndPresence() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        // Naively concatenating payloads would collapse the first two records.
        let values: [(String, Data?, String?)] = [
            ("ab", Data("c".utf8), nil),
            ("a", Data("bc".utf8), nil),
            ("ab", nil, "c"),
            ("ab", Data("c".utf8), "")
        ]
        for (text, rtf, html) in values {
            fixture.board.clearContents()
            fixture.board.setString(text, forType: .string)
            if let rtf { fixture.board.setData(rtf, forType: .rtf) }
            if let html { fixture.board.setString(html, forType: .html) }
            fixture.monitor.poll()
        }
        #expect(fixture.store.items.count == values.count)
        #expect(Set(fixture.store.items.map(\.hash)).count == values.count)
    }

    @Test func plainTextStillDeduplicatesAndRichTextRemainsSeparate() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        for _ in 0..<2 {
            fixture.board.clearContents()
            fixture.board.setString("same", forType: .string)
            fixture.monitor.poll()
        }
        fixture.board.clearContents()
        fixture.board.setString("same", forType: .string)
        fixture.board.setString("<b>same</b>", forType: .html)
        fixture.monitor.poll()
        #expect(fixture.store.items.count == 2)
        #expect(Set(fixture.store.items.map(\.kind)) == Set([.text, .rich]))
    }

    @Test func concealedAndIgnoredSourcesRemainExcludedUsingInjectedMetadata() throws {
        let fixture = try ClipboardTestFixture()
        defer { fixture.dispose() }
        var bundleID = "com.example.allowed"
        let monitor = ClipboardMonitor(
            store: fixture.store, pasteboard: fixture.board,
            sourceApplication: { (bundleID, "Fixture App") },
            ignoredApplications: { ["com.example.ignored"] }, schedulePoll: { _ in {} })
        monitor.onCapture = { fixture.store.add($0) }
        monitor.start()
        defer { monitor.stop() }
        for source in ["com.example.ignored", "com.apple.Passwords", "com.example.allowed"] {
            bundleID = source
            fixture.board.clearContents()
            fixture.board.setString(source, forType: .string)
            monitor.poll()
        }
        #expect(fixture.store.items.count == 1)
        #expect(fixture.store.items.first?.sourceBundleID == "com.example.allowed")
        #expect(fixture.store.items.first?.sourceName == "Fixture App")
        fixture.board.clearContents()
        fixture.board.setString("concealed", forType: .string)
        fixture.board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        monitor.poll()
        #expect(fixture.store.items.count == 1)
    }
}
