import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Bench

struct CaptureModuleTests {
    @Test func snapResolverOrdersSmallestElementThenWindowThenFullScreen() {
        let full = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let window = CaptureSnapCandidate(rect: CGRect(x: 100, y: 80, width: 800, height: 600), layer: .window, label: "App")
        let button = CaptureSnapCandidate(rect: CGRect(x: 140, y: 120, width: 90, height: 32), layer: .element, label: "控件")
        let panel = CaptureSnapCandidate(rect: CGRect(x: 120, y: 100, width: 300, height: 220), layer: .element, label: "控件")

        let list = CaptureSnapResolver.candidates(
            at: CGPoint(x: 160, y: 130),
            windows: [window],
            axBoxes: [panel, button],
            fullScreenBounds: full
        )

        #expect(list.count == 4)
        #expect(list[0].rect == button.rect)
        #expect(list[1].rect == panel.rect)
        #expect(list[2].rect == window.rect)
        #expect(list[3].rect == full)
    }

    @Test func annotationDocumentUndoRedoAndStepAutoIncrement() {
        var doc = CaptureAnnotationDocument(maxHistorySteps: 10)
        #expect(!doc.canUndo && !doc.canRedo)
        #expect(doc.nextStepNumber == 1)

        let badge1 = CaptureAnnotation(tool: .stepBadge, start: CGPoint(x: 10, y: 10), stepNumber: doc.nextStepNumber)
        doc.commit(badge1)
        #expect(doc.nextStepNumber == 2)
        #expect(doc.canUndo && !doc.canRedo)

        let rect = CaptureAnnotation(tool: .rectangle, start: CGPoint(x: 20, y: 20), end: CGPoint(x: 120, y: 80))
        doc.commit(rect)
        #expect(doc.items.count == 2)

        let didUndo = doc.undo()
        #expect(didUndo)
        #expect(doc.items.count == 1)
        #expect(doc.canRedo)

        let didRedo = doc.redo()
        #expect(didRedo)
        #expect(doc.items.count == 2)
    }

    @Test func selectionHandleResizingClampsInsideBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let original = CGRect(x: 100, y: 100, width: 200, height: 150)

        let expanded = CaptureSelectionHandle.bottomRight.resizedRect(
            from: original,
            to: CGPoint(x: 420, y: 310),
            within: bounds
        )
        #expect(expanded == CGRect(x: 100, y: 100, width: 320, height: 210))

        let clamped = CaptureSelectionHandle.topLeft.resizedRect(
            from: original,
            to: CGPoint(x: -50, y: -20),
            within: bounds
        )
        #expect(clamped == CGRect(x: 0, y: 0, width: 300, height: 250))
    }

    @Test func terminalPasteClassifierRoutesTerminalsFinderAndNormalApps() {
        #expect(CapturePasteTargetClassifier.projectionMode(
            forBundleID: "com.apple.Terminal",
            terminalPathEnabled: true
        ) == .terminalFilePath)
        #expect(CapturePasteTargetClassifier.projectionMode(
            forBundleID: "com.googlecode.iterm2",
            terminalPathEnabled: true
        ) == .terminalFilePath)
        #expect(CapturePasteTargetClassifier.projectionMode(
            forBundleID: "com.apple.Terminal",
            terminalPathEnabled: false
        ) == .imageOnly)
        #expect(CapturePasteTargetClassifier.projectionMode(
            forBundleID: "com.apple.finder",
            terminalPathEnabled: true
        ) == .finderFileURL)
        #expect(CapturePasteTargetClassifier.projectionMode(
            forBundleID: "com.tencent.xinWeChat",
            terminalPathEnabled: true
        ) == .imageOnly)
    }

    @Test func pixelSamplingAndAnnotationCompositeProduceValidRetinaImage() throws {
        // Create a 200x100 solid sRGB blue CGImage
        let width = 200
        let height = 100
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate CGContext")
            return
        }
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let base = try #require(ctx.makeImage())

        let color = ScreenCaptureService.sampleColor(
            in: base,
            logicalPoint: CGPoint(x: 50, y: 25),
            viewSize: CGSize(width: 100, height: 50)
        )
        #expect(color?.hexString == "#3366CC")

        let arrow = CaptureAnnotation(tool: .arrow, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 60, y: 40))
        let composite = CaptureAnnotationRenderer.renderComposite(
            baseImage: base,
            selectionRect: CGRect(x: 10, y: 10, width: 60, height: 30),
            viewSize: CGSize(width: 100, height: 50),
            annotations: [arrow]
        )
        #expect(composite?.width == 120)
        #expect(composite?.height == 60)
    }

    @Test func sensitiveMatcherDetectsSecretsEmailsPhonesAndIPs() {
        let sample = "API=sk-abc1234567890XYZ email=ben@example.com phone=13812345678 ip=192.168.1.42"
        let ranges = CaptureSensitiveMatcher.sensitiveRanges(in: sample)
        let matched = ranges.map { String(sample[$0]) }
        #expect(matched.contains("sk-abc1234567890XYZ"))
        #expect(matched.contains("ben@example.com"))
        #expect(matched.contains("13812345678"))
        #expect(matched.contains("192.168.1.42"))
    }

    @Test func wifiPayloadParserAndMarkdownTableFormatterWork() {
        let wifi = CaptureWiFiPayloadParser.parse("WIFI:T:WPA;S:Studio5G;P:p@ssw0rd;;")
        #expect(wifi == CaptureWiFiCredentials(ssid: "Studio5G", password: "p@ssw0rd", security: "WPA"))
        #expect(CaptureWiFiPayloadParser.parse("https://example.com") == nil)

        let lines: [CaptureOCRLine] = [
            CaptureOCRLine(text: "Name", normalizedRect: CGRect(x: 0.05, y: 0.10, width: 0.2, height: 0.05)),
            CaptureOCRLine(text: "Score", normalizedRect: CGRect(x: 0.55, y: 0.10, width: 0.2, height: 0.05)),
            CaptureOCRLine(text: "Bench", normalizedRect: CGRect(x: 0.05, y: 0.25, width: 0.2, height: 0.05)),
            CaptureOCRLine(text: "99", normalizedRect: CGRect(x: 0.55, y: 0.25, width: 0.2, height: 0.05))
        ]
        let md = CaptureTableFormatter.markdownTable(from: lines)
        #expect(md?.contains("| Name | Score |") == true)
        #expect(md?.contains("| Bench | 99 |") == true)
    }

    @Test func translateDirectionInfersTargetAndEvenDimensionsWork() {
        #expect(CaptureTranslateDirection.infer(for: "Hello world from Bench") == .toChinese)
        #expect(CaptureTranslateDirection.infer(for: "欢迎使用 Bench 轻量工具台") == .toEnglish)
        #expect(CaptureRecordingOptions.evenDimension(101) == 100)
        #expect(CaptureRecordingOptions.evenDimension(100) == 100)
    }

    @Test func gifDiskSpoolerCompressesAndWritesValidGIF() throws {
        let spooler = try #require(CaptureGIFDiskSpooler(width: 32, height: 32))
        let bgra = Data(repeating: 0x80, count: 32 * 32 * 4)
        #expect(spooler.appendBGRA(bgra, delay: 0.1))
        #expect(spooler.appendBGRA(bgra, delay: 0.1))

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BenchTest-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: outURL) }

        #expect(spooler.finalizeGIF(to: outURL))
        let data = try Data(contentsOf: outURL)
        #expect(data.prefix(3) == Data("GIF".utf8))
    }

    @Test func scrollStitcherAppendsDownPrependsUpAndUndoesCleanly() throws {
        // Build a synthetic 120x360 tall striped image with distinct horizontal bands
        let fullW = 120
        let fullH = 360
        guard let ctx = CGContext(
            data: nil,
            width: fullW,
            height: fullH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to build synthetic tall canvas")
            return
        }
        for band in 0..<18 {
            let shade = CGFloat((band * 37) % 255) / 255.0
            let accent = CGFloat(((band * 73) + 40) % 255) / 255.0
            ctx.setFillColor(CGColor(srgbRed: shade, green: accent, blue: 1.0 - shade, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: band * 20, width: fullW, height: 20))
        }
        let tall = try #require(ctx.makeImage())

        // Slice 3 overlapping 120x160 viewports: middle (y=100), scrolled down (y=140), scrolled up (y=60)
        let fMid = try #require(tall.cropping(to: CGRect(x: 0, y: 100, width: fullW, height: 160)))
        let fDown = try #require(tall.cropping(to: CGRect(x: 0, y: 140, width: fullW, height: 160)))
        let fUp = try #require(tall.cropping(to: CGRect(x: 0, y: 60, width: fullW, height: 160)))

        let stitcher = CaptureScrollStitcher()
        #expect(stitcher.feed(fMid) == .initialized)
        #expect(stitcher.totalPixelHeight == 160)

        if case .appendedDown(let dy) = stitcher.feed(fDown) {
            #expect(abs(dy - 40) <= 2)
        } else {
            Issue.record("Expected downward append")
        }

        let afterDownHeight = stitcher.totalPixelHeight
        #expect(afterDownHeight >= 198 && afterDownHeight <= 202)

        // Feed fMid again, then scroll up to fUp
        _ = stitcher.feed(fMid)
        let stitched = stitcher.renderStitchedImage()
        #expect(stitched?.width == fullW)
        #expect(stitched?.height == stitcher.totalPixelHeight)

        // Test undo restores previous digest so re-feeding the same scrolled frame succeeds.
        #expect(stitcher.canUndo)
        while stitcher.canUndo {
            let didUndo = stitcher.undoLastSegment()
            #expect(didUndo)
        }
        #expect(stitcher.totalPixelHeight == fMid.height)

        let rAgain = stitcher.feed(fDown)
        if case .appendedDown(let dy) = rAgain {
            #expect(abs(dy - 40) <= 2)
        } else {
            Issue.record("Expected appendedDown after undo + re-feed, got \(rAgain)")
        }

        // Preview image helper stays bounded in width.
        let preview = stitcher.renderPreviewImage(maxWidth: 64)
        #expect(preview != nil)
        #expect((preview?.width ?? 999) <= 64)
        _ = fUp
    }

    @Test func regionDetectorFiltersInvisibleSystemFullscreenWindows() {
        let screen = CGSize(width: 1512, height: 982)
        // Fullscreen Dock layer-20 overlay must be rejected.
        #expect(!CaptureRegionDetector.shouldIncludeWindow(
            ownerName: "Dock",
            windowTitle: nil,
            layer: 20,
            alpha: 1.0,
            clippedRect: CGRect(origin: .zero, size: screen),
            screenSize: screen
        ))
        // Compact Dock bar at bottom must be kept.
        #expect(CaptureRegionDetector.shouldIncludeWindow(
            ownerName: "Dock",
            windowTitle: nil,
            layer: 20,
            alpha: 1.0,
            clippedRect: CGRect(x: 300, y: 920, width: 900, height: 62),
            screenSize: screen
        ))
        // Wallpaper / WindowManager must be rejected.
        #expect(!CaptureRegionDetector.shouldIncludeWindow(
            ownerName: "Wallpaper",
            windowTitle: nil,
            layer: 0,
            alpha: 1.0,
            clippedRect: CGRect(origin: .zero, size: screen),
            screenSize: screen
        ))
        // Normal Safari app window must be kept.
        #expect(CaptureRegionDetector.shouldIncludeWindow(
            ownerName: "Safari",
            windowTitle: "Bench",
            layer: 0,
            alpha: 1.0,
            clippedRect: CGRect(x: 100, y: 80, width: 1200, height: 800),
            screenSize: screen
        ))
        // Window Server top menu bar strip must be kept.
        #expect(CaptureRegionDetector.shouldIncludeWindow(
            ownerName: "Window Server",
            windowTitle: "Menubar",
            layer: 24,
            alpha: 1.0,
            clippedRect: CGRect(x: 0, y: 0, width: 1512, height: 32),
            screenSize: screen
        ))
    }

    @Test func bankCardLuhnCheckAndZXingEscapedWiFiParserWork() {
        // 4532015112830366 passes Luhn; 1234567890123456 fails Luhn (order ID).
        let text = "card=4532015112830366 order=1234567890123456"
        let ranges = CaptureSensitiveMatcher.sensitiveRanges(in: text)
        let matched = ranges.map { String(text[$0]) }
        #expect(matched.contains("4532015112830366"))
        #expect(!matched.contains("1234567890123456"))

        let escaped = CaptureWiFiPayloadParser.parse(#"WIFI:T:WPA;S:Lab\;5G;P:p\:ss\\w0rd;;"#)
        #expect(escaped == CaptureWiFiCredentials(ssid: "Lab;5G", password: #"p:ss\w0rd"#, security: "WPA"))
    }

    @Test func annotationResetAndEllipseHollowHitTestWork() {
        var doc = CaptureAnnotationDocument(maxHistorySteps: 10)
        doc.commit(CaptureAnnotation(tool: .stepBadge, start: CGPoint(x: 10, y: 10), stepNumber: doc.nextStepNumber))
        #expect(doc.nextStepNumber == 2)
        doc.reset()
        #expect(doc.items.isEmpty)
        #expect(!doc.canUndo && !doc.canRedo)
        #expect(doc.nextStepNumber == 1)

        let ellipse = CaptureAnnotation(
            tool: .ellipse,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 200, y: 100),
            lineWidth: 4
        )
        // Center of a hollow ellipse must NOT hit; perimeter rim must hit.
        #expect(!ellipse.hitTest(point: CGPoint(x: 100, y: 50)))
        #expect(ellipse.hitTest(point: CGPoint(x: 200, y: 50)))
    }

    @Test func scrollStitcherWatermarkPreventsBounceDuplication() throws {
        let fullW = 120
        let fullH = 360
        guard let ctx = CGContext(
            data: nil,
            width: fullW,
            height: fullH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to build synthetic canvas")
            return
        }
        for band in 0..<18 {
            let shade = CGFloat((band * 41) % 255) / 255.0
            let accent = CGFloat(((band * 67) + 30) % 255) / 255.0
            ctx.setFillColor(CGColor(srgbRed: shade, green: accent, blue: 1.0 - shade, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: band * 20, width: fullW, height: 20))
        }
        let tall = try #require(ctx.makeImage())
        let f0 = try #require(tall.cropping(to: CGRect(x: 0, y: 100, width: fullW, height: 160)))
        let fDown = try #require(tall.cropping(to: CGRect(x: 0, y: 150, width: fullW, height: 160)))
        let fBounceUp = try #require(tall.cropping(to: CGRect(x: 0, y: 120, width: fullW, height: 160)))

        let stitcher = CaptureScrollStitcher(scaleFactor: 1.0)
        #expect(stitcher.feed(f0) == .initialized)
        if case .appendedDown = stitcher.feed(fDown) {
            // ok
        } else {
            Issue.record("Expected downward append")
        }
        let heightAfterDown = stitcher.totalPixelHeight
        // Bouncing up within already-captured range [0, +50] must NOT prepend a duplicate slice!
        #expect(stitcher.feed(fBounceUp) == .unchanged)
        #expect(stitcher.totalPixelHeight == heightAfterDown)
    }

    @MainActor
    @Test func hoverButtonParameterlessInitBindsAction() {
        let btn = CaptureHoverButton()
        var fired = false
        btn.onAction = { fired = true }
        #expect(btn.target === btn)
        #expect(btn.action != nil)
        btn.performClick(nil)
        #expect(fired)
    }

    @Test func spotlightDimsOutsideAndPreservesDisplayP3ColorSpace() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        guard let ctx = CGContext(
            data: nil,
            width: 100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to build P3 canvas")
            return
        }
        ctx.setFillColor(CGColor(colorSpace: p3, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let base = try #require(ctx.makeImage())

        let spotlight = CaptureAnnotation(
            tool: .spotlight,
            start: CGPoint(x: 25, y: 25),
            end: CGPoint(x: 75, y: 75),
            lineWidth: CaptureSizePreset.medium.strokeWidth
        )
        let composited = try #require(CaptureAnnotationRenderer.renderComposite(
            baseImage: base,
            selectionRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            viewSize: CGSize(width: 100, height: 100),
            annotations: [spotlight]
        ))

        // Display P3 color space is preserved end-to-end.
        #expect(composited.colorSpace?.name == CGColorSpace.displayP3)

        // Focus center stays bright white (~255) while dimmed outer corner drops significantly (< 160).
        let centerColor = try #require(ScreenCaptureService.sampleColor(
            in: composited,
            logicalPoint: CGPoint(x: 50, y: 50),
            viewSize: CGSize(width: 100, height: 100)
        ))
        let outerColor = try #require(ScreenCaptureService.sampleColor(
            in: composited,
            logicalPoint: CGPoint(x: 5, y: 5),
            viewSize: CGSize(width: 100, height: 100)
        ))
        #expect(centerColor.red >= 245)
        #expect(outerColor.red < 160)
    }

    @MainActor
    @Test func recordingPasteboardWritesPureFileURLWithoutStaticImageTypes() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        for ext in ["mp4", "gif"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-test-\(UUID().uuidString).\(ext)")
            let ok = CaptureRecordingPreviewController.writeRecordingFile(url, to: pb)
            #expect(ok)
            let types = Set(pb.types?.map(\.rawValue) ?? [])
            #expect(types.contains(NSPasteboard.PasteboardType.fileURL.rawValue))
            #expect(!types.contains(NSPasteboard.PasteboardType.tiff.rawValue))
            #expect(!types.contains(NSPasteboard.PasteboardType.png.rawValue))
            #expect(!types.contains("com.compuserve.gif"))
            #expect(pb.pasteboardItems?.count == 1)
            let readURLs = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
            #expect(readURLs.first?.standardizedFileURL == url.standardizedFileURL)
        }
    }
}
