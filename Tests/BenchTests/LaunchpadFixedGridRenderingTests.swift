import AppKit
import SwiftUI
import Testing
@testable import Bench

@MainActor
@Suite(.serialized)
struct LaunchpadFixedGridRenderingTests {
    private final class Measurements {
        var cells: [LaunchpadRenderedCell] = []
    }

    @Test func actualSwiftUIFramesAreIdenticalForThreePagesAndAShortPage() async throws {
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        let nameSets = [
            (0..<35).map { "应用\($0)" },
            (0..<35).map { "DB Browser for SQLite — a very long application name \($0)" },
            (0..<35).map { $0.isMultiple(of: 2) ? "备忘录" : "总部 | Universe\nFederation \($0)" },
            ["短页", "A very long name in a short page", "多语言\n不许换行"]
        ]
        var baseline: [LaunchpadRenderedCell] = []
        for (page, names) in nameSets.enumerated() {
            let apps = names.enumerated().map { index, name in
                LaunchpadApp(id: "render-page-\(page)-slot-\(index)",
                             url: URL(fileURLWithPath: "/__fixture__/\(page)-\(index).app"),
                             name: name, keywords: [])
            }
            let cache = LaunchpadIconCache(loader: { _ in Self.fixtureIcon() })
            await cache.prepare(apps: apps)
            let observed = Measurements()
            let grid = LaunchpadFixedGrid(apps: apps, layout: layout, iconCache: cache,
                                         recordsRenderGeometry: true, open: { _ in
                Issue.record("Offscreen rendering must not trigger an application action")
            })
            .coordinateSpace(name: "launchpad")
            .onPreferenceChange(LaunchpadGridRenderKey.self) { observed.cells = $0 }
            .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: grid)
            host.sizingOptions = []
            host.frame = CGRect(origin: .zero, size: CGSize(width: layout.gridWidth, height: layout.gridHeight))
            // No NSWindow, application run loop, orderFront, activation or global
            // events. Force only the detached hosting view's layout and bitmap.
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                Self.flushOwnView(host)
                await Task.yield()
                if observed.cells.count == apps.count { break }
            }
            let measured = observed.cells.sorted { $0.slotIndex < $1.slotIndex }
            #expect(measured.count == apps.count)
            try #require(measured.count == apps.count, "Real SwiftUI preferences must be measured; no synthetic fallback")
            for actual in measured {
                let slot = layout.slots[actual.slotIndex]
                expectClose(actual.cellFrame, slot.cellFrame)
                expectClose(actual.iconFrame, slot.iconFrameInGrid)
                expectClose(actual.labelFrame, slot.labelFrameInGrid)
                #expect(abs(actual.labelFrame.height - layout.labelHeight) <= 0.1)
                if page > 0 {
                    expectClose(actual.cellFrame, baseline[actual.slotIndex].cellFrame)
                    expectClose(actual.iconFrame, baseline[actual.slotIndex].iconFrame)
                    expectClose(actual.labelFrame, baseline[actual.slotIndex].labelFrame)
                }
            }
            if page == 0 { baseline = measured }
            try exportIfRequested(grid, size: host.bounds.size, page: page, cells: measured)
            cache.cancelAndClear()
        }
    }

    @Test func actualPageDeckKeepsTheSameViewportCoordinatesAfterPaging() async throws {
        let size = CGSize(width: 1440, height: 900)
        let layout = LaunchpadLayout(size: size)
        let apps = (0..<105).map { index in
            LaunchpadApp(id: "deck-\(index)", url: URL(fileURLWithPath: "/__fixture__/\(index).app"),
                         name: index < 35 ? "应用\(index)" : "Very long application title\n第\(index)个应用", keywords: [])
        }
        let controller = LaunchpadController(
            enabled: true, presenter: OffscreenPresenter(), catalog: { apps },
            iconLoader: { _ in Self.fixtureIcon() }, saveEnabled: { _ in }, applyPolicy: { _, _ in },
            launchApplication: { _ in Issue.record("Unexpected app launch") },
            schedule: { _, _ in {} }, clock: { 0 },
            animatePage: { changes, completion in changes(); completion() })
        controller.show()
        let session = try #require(controller.presentation.id)
        let root = LaunchpadView(controller: controller, session: session)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        var baseline: [CGRect] = []
        for page in 0..<3 {
            controller.goToPage(page)
            await controller.prepareIcons(session: session)
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                Self.flushOwnView(host)
                await Task.yield()
            }
            let frames = PreviewGridGeometryEvidence.visibleFrames(controller.observedGridFrames,
                                                                   in: layout.gridViewportFrame)
                .sorted { abs($0.minY - $1.minY) > 0.1 ? $0.minY < $1.minY : $0.minX < $1.minX }
            try #require(frames.count == 35, "page=\(page), committed=\(controller.page), transitioning=\(controller.isPageTransitioning), deck=\(controller.renderedPages.map(\.index)), offset=\(controller.renderOffset), measured=\(controller.observedGridFrames)")
            for index in 0..<35 {
                let expected = layout.slots[index].cellFrame.offsetBy(dx: layout.gridFrame.minX,
                                                                     dy: layout.gridFrame.minY)
                expectClose(frames[index], expected)
                if page > 0 { expectClose(frames[index], baseline[index]) }
            }
            if page == 0 { baseline = frames }
        }
        controller.shutdown()
    }

    private final class OffscreenPresenter: LaunchpadPresenting {
        func show(controller: LaunchpadController, session: UUID, onReady: (Int) -> Void,
                  onInput: @escaping (LaunchpadWindowInput) -> Bool, onDeactivate: @escaping () -> Void) -> Bool {
            onReady(17)
            return true
        }
        func hide(animated: Bool, completion: @escaping () -> Void) { completion() }
        func closeImmediately() {}
    }

    private static func flushOwnView(_ view: NSView) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
    }

    private func expectClose(_ actual: CGRect, _ expected: CGRect) {
        #expect(abs(actual.minX - expected.minX) <= 0.1)
        #expect(abs(actual.minY - expected.minY) <= 0.1)
        #expect(abs(actual.width - expected.width) <= 0.1)
        #expect(abs(actual.height - expected.height) <= 0.1)
    }

    private static func fixtureIcon() -> NSImage {
        NSImage(size: NSSize(width: 96, height: 96), flipped: false) { _ in
            NSColor.systemTeal.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: 10, width: 76, height: 76), xRadius: 16, yRadius: 16).fill()
            return true
        }
    }

    private func exportIfRequested<V: View>(_ view: V, size: CGSize, page: Int, cells: [LaunchpadRenderedCell]) throws {
        guard let output = ProcessInfo.processInfo.environment["BENCH_GRID_RENDER_OUTPUT"], output.hasPrefix("/") else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Use SwiftUI's renderer for a legible synthetic fixture image; AppKit
        // cacheDisplay above is only used to force detached-host layout (its
        // layer-backed pixel contents are not a desktop visual acceptance test).
        let renderer = ImageRenderer(content: view.background(Color(white: 0.40)))
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("raster-page-\(page + 1).png"), options: .atomic)
        let data = try JSONSerialization.data(withJSONObject: cells.map {
            ["slot": $0.slotIndex, "app": $0.appID,
             "cell": NSStringFromRect($0.cellFrame), "icon": NSStringFromRect($0.iconFrame),
             "label": NSStringFromRect($0.labelFrame)] as [String: Any]
        }, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("page-\(page + 1)-frames.json"), options: .atomic)
    }
}
