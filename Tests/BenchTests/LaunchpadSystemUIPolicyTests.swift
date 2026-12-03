import AppKit
import Testing
@testable import Bench

struct LaunchpadSystemUIPolicyTests {
    @Test func hidesBothBarsWithoutEdgeReveal() {
        let options = LaunchpadSystemUIPolicy.presentationOptions
        #expect(options == [.hideDock, .hideMenuBar])
        #expect(options.rawValue == 10)
        #expect(options.intersection([.autoHideDock, .autoHideMenuBar]).isEmpty)
    }

    @Test func coversMenuAndStatusLevelsWithoutUsingPopupLevel() {
        let level = LaunchpadSystemUIPolicy.windowLevel.rawValue
        #expect(level == max(NSWindow.Level.mainMenu.rawValue, NSWindow.Level.statusBar.rawValue) + 1)
        #expect(level > NSWindow.Level.mainMenu.rawValue)
        #expect(level > NSWindow.Level.statusBar.rawValue)
        #expect(level < NSWindow.Level.popUpMenu.rawValue)
        // Layer ordering is not pixel or Space-behavior acceptance.
    }

    @Test func levelControlsRequireExplicitPreviewInspection() {
        let args = ["Bench", "--preview-overlay-level", "3"]
        #expect(LaunchpadSystemUIPolicy.inspectionWindowLevel(arguments: args, isPreview: true, isInspection: true) == .floating)
        #expect(LaunchpadSystemUIPolicy.inspectionWindowLevel(arguments: args, isPreview: false, isInspection: true) == nil)
        #expect(LaunchpadSystemUIPolicy.inspectionWindowLevel(arguments: args, isPreview: true, isInspection: false) == nil)
        for invalid in [["Bench"], ["Bench", "--preview-overlay-level"], ["Bench", "--preview-overlay-level", "9999"], ["Bench", "--preview-overlay-level", "invalid"]] {
            #expect(LaunchpadSystemUIPolicy.inspectionWindowLevel(arguments: invalid, isPreview: true, isInspection: true) == nil)
        }
    }

    @Test func leavesApplicationSwitchingAndEscapeAvailable() {
        let options = LaunchpadSystemUIPolicy.presentationOptions
        let restrictions: NSApplication.PresentationOptions = [
            .disableProcessSwitching, .disableForceQuit, .disableSessionTermination,
            .disableAppleMenu, .disableHideApplication, .fullScreen
        ]
        #expect(options.intersection(restrictions).isEmpty)
        // The policy requests options only; actual hide/restore is checked by
        // the packaged own-menu inspection, not proven by this unit test.
    }
}
