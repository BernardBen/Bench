import Foundation
import SwiftUI
import AppKit

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func apply() {
        NSApp?.appearance = nsAppearance
    }
}

enum BenchPaths {
    static let support: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RuntimeConfiguration.dataDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func file(_ name: String) -> URL {
        support.appendingPathComponent(name)
    }


}

enum Defaults {
    private static let store = UserDefaults.standard

    static var launchpadEnabled: Bool {
        get {
            if RuntimeConfiguration.isUIInspection { return true }
            return store.object(forKey: "launchpad.enabled") == nil ? true : store.bool(forKey: "launchpad.enabled")
        }
        set { store.set(newValue, forKey: "launchpad.enabled") }
    }

    /// Dock presence toggle for Bench Launchpad. Default off: the app keeps
    /// its existing Dock behavior and this opt-in only adds a Launchpad entry.
    static var launchpadDockVisible: Bool {
        get { store.object(forKey: "launchpad.dockVisible") == nil ? false : store.bool(forKey: "launchpad.dockVisible") }
        set { store.set(newValue, forKey: "launchpad.dockVisible") }
    }

    static var systemLaunchpadSavedIndex: Int? {
        get {
            guard store.object(forKey: "launchpad.systemDockSavedIndex") != nil else { return nil }
            return store.integer(forKey: "launchpad.systemDockSavedIndex")
        }
        set {
            if let newValue {
                store.set(newValue, forKey: "launchpad.systemDockSavedIndex")
            } else {
                store.removeObject(forKey: "launchpad.systemDockSavedIndex")
            }
        }
    }

    // Modules
    static func moduleEnabled(_ id: ModuleID, default fallback: Bool) -> Bool {
        if RuntimeConfiguration.isUIInspection { return false }
        let key = "module.\(id.rawValue).enabled"
        if store.object(forKey: key) == nil {
            return RuntimeConfiguration.defaultModuleEnabled(fallback, isPreview: RuntimeConfiguration.isPreview)
        }
        return store.bool(forKey: key)
    }

    static func setModuleEnabled(_ id: ModuleID, _ value: Bool) {
        store.set(value, forKey: "module.\(id.rawValue).enabled")
    }

    // General
    static var hasCompletedOnboarding: Bool {
        get { store.bool(forKey: "onboarding.completed") }
        set { store.set(newValue, forKey: "onboarding.completed") }
    }

    static var launchAtLogin: Bool {
        get { store.bool(forKey: "general.launchAtLogin") }
        set { store.set(newValue, forKey: "general.launchAtLogin") }
    }

    static var openMainWindowOnLaunch: Bool {
        get { store.bool(forKey: "general.openMainWindowOnLaunch") }
        set { store.set(newValue, forKey: "general.openMainWindowOnLaunch") }
    }

    static var appearanceMode: AppearanceMode {
        get {
            guard let raw = store.string(forKey: "general.appearance"),
                  let mode = AppearanceMode(rawValue: raw) else { return .system }
            return mode
        }
        set {
            store.set(newValue.rawValue, forKey: "general.appearance")
        }
    }

    static var menuBarIcon: Bool {
        get { store.object(forKey: "general.menuBarIcon") == nil ? true : store.bool(forKey: "general.menuBarIcon") }
        set { store.set(newValue, forKey: "general.menuBarIcon") }
    }

    // Clipboard
    static var storedClipboardCapacity: Int? {
        store.object(forKey: "clipboard.capacity") == nil ? nil : store.integer(forKey: "clipboard.capacity")
    }

    static func saveClipboardCapacity(_ value: Int) {
        if !RuntimeConfiguration.isUIInspection { store.set(value, forKey: "clipboard.capacity") }
    }

    static var clipboardIgnoreApps: [String] {
        get { store.stringArray(forKey: "clipboard.ignoreApps") ?? [] }
        set { store.set(newValue, forKey: "clipboard.ignoreApps") }
    }

    static var clipboardPastePlainByDefault: Bool {
        get { store.bool(forKey: "clipboard.plainDefault") }
        set { store.set(newValue, forKey: "clipboard.plainDefault") }
    }

    static var clipboardShowSourceApp: Bool {
        get { store.object(forKey: "clipboard.sourceApp") == nil ? true : store.bool(forKey: "clipboard.sourceApp") }
        set { store.set(newValue, forKey: "clipboard.sourceApp") }
    }

    // Mouse
    static var mouseSmoothEnabled: Bool {
        get { store.object(forKey: "mouse.smooth") == nil ? true : store.bool(forKey: "mouse.smooth") }
        set { store.set(newValue, forKey: "mouse.smooth") }
    }

    static var mouseInvertVertical: Bool {
        get { store.bool(forKey: "mouse.invertVertical") }
        set { store.set(newValue, forKey: "mouse.invertVertical") }
    }

    static var mouseInvertHorizontal: Bool {
        get { store.bool(forKey: "mouse.invertHorizontal") }
        set { store.set(newValue, forKey: "mouse.invertHorizontal") }
    }

    static var mouseIncludeTrackpad: Bool {
        get { store.bool(forKey: "mouse.includeTrackpad") }
        set { store.set(newValue, forKey: "mouse.includeTrackpad") }
    }

    static var mouseBypassModifiers: Bool {
        get { store.object(forKey: "mouse.bypassModifiers") == nil ? true : store.bool(forKey: "mouse.bypassModifiers") }
        set { store.set(newValue, forKey: "mouse.bypassModifiers") }
    }

    static var mouseSmoothStep: Double {
        get { store.object(forKey: "mouse.step") == nil ? 1.0 : store.double(forKey: "mouse.step") }
        set { store.set(newValue, forKey: "mouse.step") }
    }

    static var mouseSpeedPresetRaw: String? {
        get { store.string(forKey: "mouse.speedPreset") }
        set {
            if let newValue {
                store.set(newValue, forKey: "mouse.speedPreset")
            } else {
                store.removeObject(forKey: "mouse.speedPreset")
            }
        }
    }

    static var mouseSmoothDuration: Double {
        get { store.object(forKey: "mouse.duration") == nil ? 0.20 : store.double(forKey: "mouse.duration") }
        set { store.set(newValue, forKey: "mouse.duration") }
    }

    static var mouseHorizontalSensitivity: Double {
        get { store.object(forKey: "mouse.horizontal") == nil ? 1.0 : store.double(forKey: "mouse.horizontal") }
        set { store.set(newValue, forKey: "mouse.horizontal") }
    }

    static var mouseButtonActions: [String: String] {
        get { store.dictionary(forKey: "mouse.buttons") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "mouse.buttons") }
    }

    static var mouseGestureActions: [String: String] {
        get { store.dictionary(forKey: "mouse.gestures") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "mouse.gestures") }
    }

    static var mouseDisabledApps: [String] {
        get { store.stringArray(forKey: "mouse.disabledApps") ?? [] }
        set { store.set(newValue, forKey: "mouse.disabledApps") }
    }

    static var mouseGestureButton: Int64 {
        get { store.object(forKey: "mouse.gestureButton") == nil ? 3 : Int64(store.integer(forKey: "mouse.gestureButton")) }
        set { store.set(Int(newValue), forKey: "mouse.gestureButton") }
    }

    // Window Tiling
    static var windowTilingGap: Int {
        get { store.object(forKey: "windowTiling.gap") == nil ? 0 : store.integer(forKey: "windowTiling.gap") }
        set { store.set(newValue, forKey: "windowTiling.gap") }
    }

    static var windowSplitPreset: String {
        get { store.string(forKey: "windowTiling.splitPreset") ?? "leftRight" }
        set { store.set(newValue, forKey: "windowTiling.splitPreset") }
    }

    // Battery Monitor
    static var batteryShowInMenuBar: Bool {
        get { store.object(forKey: "battery.showInMenuBar") == nil ? true : store.bool(forKey: "battery.showInMenuBar") }
        set { store.set(newValue, forKey: "battery.showInMenuBar") }
    }

    static var batteryLowAlertEnabled: Bool {
        get { store.object(forKey: "battery.lowAlertEnabled") == nil ? true : store.bool(forKey: "battery.lowAlertEnabled") }
        set { store.set(newValue, forKey: "battery.lowAlertEnabled") }
    }

    static var batteryLowThreshold: Int {
        get { store.object(forKey: "battery.lowThreshold") == nil ? 20 : store.integer(forKey: "battery.lowThreshold") }
        set { store.set(newValue, forKey: "battery.lowThreshold") }
    }

    // Storage Management
    static var storageAlertEnabled: Bool {
        get { store.object(forKey: "storage.alertEnabled") == nil ? true : store.bool(forKey: "storage.alertEnabled") }
        set { store.set(newValue, forKey: "storage.alertEnabled") }
    }

    static var storageLowFreeThresholdGB: Int {
        get { store.object(forKey: "storage.lowFreeThresholdGB") == nil ? 15 : store.integer(forKey: "storage.lowFreeThresholdGB") }
        set { store.set(newValue, forKey: "storage.lowFreeThresholdGB") }
    }

    static var storageHighSwapThresholdGB: Int {
        get { store.object(forKey: "storage.highSwapThresholdGB") == nil ? 8 : store.integer(forKey: "storage.highSwapThresholdGB") }
        set { store.set(newValue, forKey: "storage.highSwapThresholdGB") }
    }

    // Capture
    static var captureAutoSnap: Bool {
        get { store.object(forKey: "capture.autoSnap") == nil ? true : store.bool(forKey: "capture.autoSnap") }
        set { store.set(newValue, forKey: "capture.autoSnap") }
    }

    static var captureTerminalPathPaste: Bool {
        get { store.object(forKey: "capture.terminalPathPaste") == nil ? true : store.bool(forKey: "capture.terminalPathPaste") }
        set { store.set(newValue, forKey: "capture.terminalPathPaste") }
    }

    static var captureSaveDirectory: String? {
        get { store.string(forKey: "capture.saveDirectory") }
        set { store.set(newValue, forKey: "capture.saveDirectory") }
    }

    static var captureDefaultLineWidth: Double {
        get {
            let v = store.double(forKey: "capture.defaultLineWidth")
            return v > 0 ? v : 3.0
        }
        set { store.set(newValue, forKey: "capture.defaultLineWidth") }
    }

    static var captureRecordingFormat: String {
        get { store.string(forKey: "capture.recordingFormat") ?? "mp4" }
        set { store.set(newValue, forKey: "capture.recordingFormat") }
    }

    static var captureRecordingSystemAudio: Bool {
        get { store.object(forKey: "capture.recordingSystemAudio") == nil ? false : store.bool(forKey: "capture.recordingSystemAudio") }
        set { store.set(newValue, forKey: "capture.recordingSystemAudio") }
    }

    static var captureRecordingClickRipple: Bool {
        get { store.object(forKey: "capture.recordingClickRipple") == nil ? true : store.bool(forKey: "capture.recordingClickRipple") }
        set { store.set(newValue, forKey: "capture.recordingClickRipple") }
    }

    static var captureSelectionTranslateEnabled: Bool {
        get { store.bool(forKey: "capture.selectionTranslateEnabled") }
        set { store.set(newValue, forKey: "capture.selectionTranslateEnabled") }
    }

    static var storageProjectRoots: [String] {
        get { store.stringArray(forKey: "storage.projectRoots") ?? [] }
        set { store.set(newValue, forKey: "storage.projectRoots") }
    }
}

// MARK: - Formatters

enum Fmt {
    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    static func ago(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 8 { return "刚刚" }
        return relative.localizedString(for: date, relativeTo: Date())
    }
}
