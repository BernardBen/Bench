import Testing
@testable import Bench

struct RuntimeConfigurationTests {
    @Test func previewUsesSeparateDataDirectory() {
        #expect(RuntimeConfiguration.dataDirectoryName(isPreview: true) == "Bench Preview")
        #expect(RuntimeConfiguration.dataDirectoryName(isPreview: false) == "Bench")
    }

    @Test func uiInspectionRequiresExplicitPreviewAndAbsoluteOutputPath() {
        #expect(!RuntimeConfiguration.uiInspectionEnabled(isPreview: false, arguments: ["Bench", "--preview-ui-check", "/tmp/fixture"]))
        #expect(!RuntimeConfiguration.uiInspectionEnabled(isPreview: true, arguments: ["Bench"]))
        #expect(!RuntimeConfiguration.uiInspectionEnabled(isPreview: true, arguments: ["Bench", "--preview-ui-check"]))
        #expect(!RuntimeConfiguration.uiInspectionEnabled(isPreview: true, arguments: ["Bench", "--preview-ui-check", "relative"]))
        #expect(RuntimeConfiguration.uiInspectionEnabled(isPreview: true, arguments: ["Bench", "--preview-ui-check", "/tmp/fixture"]))
    }

    @Test func previewBackgroundModulesDefaultOff() {
        #expect(!RuntimeConfiguration.defaultModuleEnabled(true, isPreview: true))
        #expect(!RuntimeConfiguration.defaultModuleEnabled(false, isPreview: true))
        #expect(RuntimeConfiguration.defaultModuleEnabled(true, isPreview: false))
        #expect(!RuntimeConfiguration.defaultModuleEnabled(false, isPreview: false))
    }
}
