import Foundation
import Testing
@testable import Bench

struct ActiveFeaturePolicyTests {
    @Test func onlyExposedModulesStartInToolbox() {
        #expect(ActiveFeaturePolicy.moduleIDs == [.clipboard, .mouse, .windowTiling, .battery, .storage])
        #expect(ModuleID.allCases == ActiveFeaturePolicy.moduleIDs)
        #expect(SettingsSection.allCases == [.launchpad, .clipboard, .mouse, .windowTiling, .battery, .storage, .general, .permissions, .shortcuts])
        #expect(ShortcutAction.allCases == [.summon, .clipboard, .mouseSmooth])
    }

    @Test func unimplementedPermissionsAreNeverRequested() {
        #expect(PermissionKind.allCases == [.accessibility, .notifications])
        #expect(PermissionKind.supported == [.accessibility, .notifications])
        #expect(PermissionKind.corePermissions == [.accessibility])
        #expect(PermissionKind.optionalPermissions == [.notifications])
        #expect(PermissionKind(rawValue: "inputMonitoring") == nil)
        #expect(PermissionKind(rawValue: "screenRecording") == nil)
        #expect(PermissionKind.notifications.isOptionalReminder)
        #expect(!PermissionKind.accessibility.isOptionalReminder)
        #expect(!PermissionKind.notifications.isRequiredNow)
        #expect(PermissionKind.allCases.allSatisfy { !$0.isRequiredNow })
    }

    @Test func sourcesNeverReferenceInputMonitoringOrIOHIDManager() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourcesDir = root.appendingPathComponent("Sources/Bench")
        let enumerator = FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let forbidden = [
            "kIOHIDRequestTypeListenEvent",
            "IOHIDCheckAccess",
            "IOHIDRequestAccess",
            "IOHIDManagerOpen",
            "Privacy_ListenEvent",
            ".inputMonitoring"
        ]
        var fileCount = 0
        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            fileCount += 1
            let content = try String(contentsOf: file, encoding: .utf8)
            for token in forbidden {
                #expect(!content.contains(token), "Found forbidden token \(token) in \(file.lastPathComponent)")
            }
        }
        #expect(fileCount > 0)
    }
}
