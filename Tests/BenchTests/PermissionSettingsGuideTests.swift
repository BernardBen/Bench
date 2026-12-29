import AppKit
import Foundation
import Testing
@testable import Bench

struct PermissionSettingsGuideTests {
    @Test func supportsSettingsDragGuideOnlyForAccessibility() {
        #expect(PermissionKind.accessibility.supportsSettingsDragGuide)
        #expect(PermissionKind.screenRecording.supportsSettingsDragGuide)
        #expect(!PermissionKind.notifications.supportsSettingsDragGuide)
        #expect(PermissionKind.accessibility.tccServiceName == "Accessibility")
        #expect(PermissionKind.screenRecording.tccServiceName == "ScreenCapture")
        #expect(PermissionKind.notifications.tccServiceName == nil)
    }

    @Test func dockOriginAlignsAndDetectsOcclusion() {
        let wide = CGRect(x: 200, y: 100, width: 715, height: 640)
        #expect(PermissionSettingsDockGeometry.dockOrigin(
            settingsQuartzBounds: wide,
            occludersAbove: [],
            primaryScreenHeight: 1000,
            kind: .accessibility
        ) == NSPoint(x: 427, y: 274))

        let occluder = CGRect(x: 400, y: 600, width: 300, height: 200)
        #expect(PermissionSettingsDockGeometry.dockOrigin(
            settingsQuartzBounds: wide,
            occludersAbove: [occluder],
            primaryScreenHeight: 1000,
            kind: .accessibility
        ) == nil)
    }

    @Test func tccResetterGuardsGrantedAndInspection() {
        #expect(PermissionTCCResetter.shouldReset(
            kind: .accessibility, isCurrentlyGranted: false, bundleID: "com.ben.bench.preview", isUIInspection: false
        ))
        #expect(!PermissionTCCResetter.shouldReset(
            kind: .accessibility, isCurrentlyGranted: true, bundleID: "com.ben.bench.preview", isUIInspection: false
        ))
        #expect(!PermissionTCCResetter.shouldReset(
            kind: .accessibility, isCurrentlyGranted: false, bundleID: "com.ben.bench.preview", isUIInspection: true
        ))
        #expect(!PermissionTCCResetter.shouldReset(
            kind: .notifications, isCurrentlyGranted: false, bundleID: "com.ben.bench.preview", isUIInspection: false
        ))
    }

    @Test func clipHistoryDragStagesRealImageAndTextOrJsonFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BenchDragTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt = ClipHistoryDrag.stageTextFile(content: "Hello Bench\nLine 2", in: dir)
        #expect(txt?.pathExtension == "txt")
        #expect(txt?.lastPathComponent.hasPrefix("Hello-Bench-") == true)

        let json = ClipHistoryDrag.stageTextFile(content: #"{"a":1}"#, in: dir)
        #expect(json?.pathExtension == "json")

        let srcImg = dir.appendingPathComponent("raw.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: srcImg)
        let staged = ClipHistoryDrag.stageImageFile(from: srcImg, in: dir.appendingPathComponent("out"))
        #expect(staged?.pathExtension == "png")
        #expect(staged?.lastPathComponent.hasPrefix("Bench-Image-") == true)
    }
}
