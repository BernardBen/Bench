import Testing
import SwiftUI
@testable import Bench

/// Plain memory only: never uses UserDefaults or a running tap.
@MainActor
private final class MouseMappingMemory {
    var buttons: [String: String] = [:]
    var gestures: [String: String] = [:]
    var buttonWrites = 0
    var gestureWrites = 0

    var persistence: MouseActionPersistence {
        MouseActionPersistence(
            loadButtons: { self.buttons },
            saveButtons: { self.buttons = $0; self.buttonWrites += 1 },
            loadGestures: { self.gestures },
            saveGestures: { self.gestures = $0; self.gestureWrites += 1 }
        )
    }
}

struct MouseConfigurationTests {
    @MainActor
    @Test
    func testActualButtonBindingsSaveReloadAndResolveEveryAction() {
        let memory = MouseMappingMemory()
        let module = MouseModule(actionPersistence: memory.persistence)
        #expect(module.requiredPermissions == [.accessibility])
        for button in MouseButtonID.allCases {
            let binding = module.actionBinding(for: button)
            for action in MouseAction.allCases {
                binding.wrappedValue = action.rawValue
                #expect(binding.wrappedValue == action.rawValue)
                #expect(memory.buttons[button.rawValue] == action.rawValue)
                let reloaded = MouseModule(actionPersistence: memory.persistence)
                #expect(reloaded.action(for: button) == action)
                #expect(MouseActionResolver.action(forEventButton: button.eventButton, in: reloaded.buttonActions) == action)
                #expect(!reloaded.isEnabled)
                #expect(!reloaded.tap.isInstalled)
            }
        }
        #expect(memory.buttonWrites == MouseButtonID.allCases.count * MouseAction.allCases.count)
        #expect(memory.gestureWrites == 0)
        #expect(!module.isEnabled)
        #expect(!module.tap.isInstalled)
    }

    @MainActor
    @Test
    func testActualGestureBindingsSaveReloadAndResolveEveryAction() {
        let memory = MouseMappingMemory()
        let module = MouseModule(actionPersistence: memory.persistence)
        for direction in MouseGestureDirection.allCases {
            let binding = module.actionBinding(for: direction)
            for action in MouseAction.allCases {
                binding.wrappedValue = action.rawValue
                #expect(binding.wrappedValue == action.rawValue)
                #expect(memory.gestures[direction.rawValue] == action.rawValue)
                let reloaded = MouseModule(actionPersistence: memory.persistence)
                #expect(reloaded.action(for: direction) == action)
                #expect(MouseActionResolver.action(for: direction, in: reloaded.gestureActions) == action)
            }
        }
        #expect(memory.gestureWrites == MouseGestureDirection.allCases.count * MouseAction.allCases.count)
        #expect(memory.buttonWrites == 0)
        #expect(!module.isEnabled)
        #expect(!module.tap.isInstalled)
    }

    @MainActor
    @Test
    func testSettersAndNativeFallbackUseSamePersistenceWithoutMigration() {
        let memory = MouseMappingMemory()
        memory.buttons = ["back": "spaceLeft", "forward": "unknown"]
        memory.gestures = ["up": "unknown"]
        let module = MouseModule(actionPersistence: memory.persistence)
        #expect(module.actionBinding(for: MouseButtonID.back).wrappedValue == "spaceLeft")
        #expect(module.actionBinding(for: MouseButtonID.forward).wrappedValue == "none")
        #expect(module.actionBinding(for: MouseGestureDirection.up).wrappedValue == "none")
        #expect(memory.buttonWrites == 0)
        #expect(memory.gestureWrites == 0)
        #expect(memory.buttons["forward"] == "unknown")
        module.setAction(.copy, for: MouseButtonID.middle)
        module.setAction(.paste, for: MouseGestureDirection.down)
        module.actionBinding(for: MouseButtonID.back).wrappedValue = "none"
        let reloaded = MouseModule(actionPersistence: memory.persistence)
        #expect(reloaded.action(for: MouseButtonID.middle) == .copy)
        #expect(reloaded.action(for: MouseGestureDirection.down) == .paste)
        #expect(reloaded.action(for: MouseButtonID.back) == .none)
        #expect(memory.buttons["back"] == "none")
    }

    @Test
    func testActionStatusUsesEnabledPermissionAndListenerState() {
        for permission in [false, true] {
            for installed in [false, true] {
                let status = MouseConfigurationStatus(isEnabled: false, accessibilityGranted: permission, tapInstalled: installed)
                #expect(status == .disabled)
                #expect(status.text == "已保存，启用后生效")
            }
        }
        for installed in [false, true] {
            let status = MouseConfigurationStatus(isEnabled: true, accessibilityGranted: false, tapInstalled: installed)
            #expect(status == .awaitingAccessibility)
            #expect(status.text == "等待辅助功能授权")
        }
        let unready = MouseConfigurationStatus(isEnabled: true, accessibilityGranted: true, tapInstalled: false)
        #expect(unready == .listenerUnavailable)
        #expect(unready.text == "监听未就绪")
        let active = MouseConfigurationStatus(isEnabled: true, accessibilityGranted: true, tapInstalled: true)
        #expect(active == .active)
        #expect(active.text == "监听已启动")
    }

    @Test func detectsOriginalLogiAgentAndDeduplicatesToolProcesses() {
        #expect(MouseToolConflicts.names(for: ["com.logitech.manager.daemon"]) == ["Logi Options"])
        #expect(MouseToolConflicts.names(for: ["com.logitech.manager.daemon", "com.logitech.Logi-Options"]) == ["Logi Options"])
        #expect(MouseToolConflicts.names(for: ["com.logi.optionsplus", "com.logi.logioptionsplus"]) == ["Logi Options+"])
        #expect(MouseToolConflicts.names(for: ["com.example.unrelated"]).isEmpty)
    }

    @Test func explicitRecheckRetriesOnlyMissingTapWithFreshGrant() {
        var permissions = MouseRuntimePermissions()
        let granted: [PermissionKind: PermissionState] = [.accessibility: .granted, .notifications: .granted]
        _ = permissions.update(granted, running: true)
        #expect(permissions.update(granted, running: true).isEmpty)
        #expect(permissions.update(granted, running: true, retry: [.tap]) == [.tap])
        #expect(permissions.update([.notifications: .granted], running: true, retry: [.tap]).isEmpty)
        #expect(permissions.update(granted, running: false, retry: [.tap]).isEmpty)
        _ = permissions.update([.accessibility: .denied], running: true)
        #expect(permissions.update([.accessibility: .denied], running: true, retry: [.tap]).isEmpty)
    }

    @Test func onlyCheckedAccessibilityChangesAffectTap() {
        var permissions = MouseRuntimePermissions()
        #expect(permissions.update([:], running: true).isEmpty)
        #expect(permissions.update([.notifications: .granted], running: true).isEmpty)
        #expect(permissions.update([.accessibility: .granted], running: false).isEmpty)
        #expect(permissions[.accessibility] == .granted)
        #expect(permissions.update([.accessibility: .granted], running: true).isEmpty)
        #expect(permissions.update([.accessibility: .denied], running: true) == [.tap])
        #expect(permissions.update([.accessibility: .denied], running: true).isEmpty)
        #expect(permissions.update([.accessibility: .granted], running: true) == [.tap])
        #expect(permissions.update([.accessibility: .denied], running: false).isEmpty)
        #expect(permissions[.accessibility] == .denied)
    }
}
