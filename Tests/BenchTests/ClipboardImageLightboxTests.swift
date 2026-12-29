import AppKit
import Testing
@testable import Bench

struct ClipboardImageLightboxTests {
    @Test func preferredPanelSizeRespectsScreenBoundsAndMinimumSize() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)

        let huge = ClipboardImageLightboxLayout.preferredPanelSize(
            for: NSSize(width: 3840, height: 2160),
            visibleFrame: visible
        )
        #expect(huge.width <= floor(visible.width * 0.86))
        #expect(huge.height <= floor(visible.height * 0.86))

        let tiny = ClipboardImageLightboxLayout.preferredPanelSize(
            for: NSSize(width: 80, height: 60),
            visibleFrame: visible
        )
        #expect(tiny.width >= ClipboardImageLightboxLayout.minimumSize.width)
        #expect(tiny.height >= ClipboardImageLightboxLayout.minimumSize.height)
    }

    @MainActor
    @Test func lightboxModelClampsZoomAndResetsPanAtBaseScale() {
        let model = ClipboardImageLightboxModel()
        model.setZoom(10.0)
        #expect(model.zoomScale == ClipboardImageLightboxModel.maxZoom)

        model.panOffset = CGSize(width: 40, height: -20)
        model.setZoom(0.2)
        #expect(model.zoomScale == ClipboardImageLightboxModel.minZoom)
        #expect(model.panOffset == .zero)

        model.resetZoom()
        #expect(model.zoomScale == 1.0)
        #expect(model.zoomPercentageText == "100%")
    }
}
