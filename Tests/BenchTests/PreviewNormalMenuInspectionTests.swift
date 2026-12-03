import Foundation
import Testing
@testable import Bench

struct PreviewNormalMenuInspectionTests {
    @Test func requiresExplicitPreviewAndAbsoluteTraceDestination() {
        let args = ["Bench", "--preview-normal-status-menu-check", "--launchpad-menu-trace", "/tmp/bench-check"]
        #expect(PreviewLaunchpadMenuInspection.normalRequestedDirectory(arguments: args, isPreview: true)?.path == "/tmp/bench-check")
        #expect(PreviewLaunchpadMenuInspection.normalRequestedDirectory(arguments: args, isPreview: false) == nil)
        #expect(!RuntimeConfiguration.uiInspectionEnabled(isPreview: true, arguments: args))
    }

    @Test func normalInspectionNeverActivatesFromTraceAloneOrAmbiguousMode() {
        for args in [
            ["Bench", "--launchpad-menu-trace", "/tmp/bench-check"],
            ["Bench", "--preview-normal-status-menu-check"],
            ["Bench", "--preview-normal-status-menu-check", "--launchpad-menu-trace", "relative"],
            ["Bench", "--preview-normal-status-menu-check", "--launchpad-menu-trace", "/tmp/bench-check", "--preview-ui-check", "/tmp/other"]
        ] {
            #expect(PreviewLaunchpadMenuInspection.normalRequestedDirectory(arguments: args, isPreview: true) == nil)
        }
    }
}
