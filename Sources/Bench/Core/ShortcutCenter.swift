import Foundation
import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Shortcut model

enum ShortcutAction: String, CaseIterable, Identifiable {
    case summon
    case clipboard
    case captureRegion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .summon: return "打开工作台"
        case .clipboard: return "剪贴板历史"
        case .captureRegion: return "区域截图"
        }
    }

    var detail: String {
        switch self {
        case .summon: return "显示或隐藏主窗口"
        case .clipboard: return "在指针附近打开剪贴板面板"
        case .captureRegion: return "冻结屏幕并框选截图与标注"
        }
    }

    var icon: String {
        switch self {
        case .summon: return "macwindow"
        case .clipboard: return "doc.on.clipboard"
        case .captureRegion: return "viewfinder"
        }
    }

    var defaultCombo: KeyCombo {
        switch self {
        case .summon: return KeyCombo(keyCode: UInt32(kVK_ANSI_B), carbonModifiers: UInt32(cmdKey | optionKey))
        case .clipboard: return KeyCombo.doubleTap(UInt32(cmdKey))
        case .captureRegion: return KeyCombo(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(optionKey))
        }
    }
}

struct KeyCombo: Codable, Equatable, Hashable {
    static let doubleTapKeyCode: UInt32 = UInt32.max

    var keyCode: UInt32
    var carbonModifiers: UInt32

    var isDoubleTapModifier: Bool { keyCode == Self.doubleTapKeyCode }

    static func doubleTap(_ modifier: UInt32) -> KeyCombo {
        KeyCombo(keyCode: doubleTapKeyCode, carbonModifiers: modifier)
    }

    static func doubleTap(modifierFlag: NSEvent.ModifierFlags) -> KeyCombo? {
        guard let carbon = Self.singleCarbonModifier(from: modifierFlag) else { return nil }
        return doubleTap(carbon)
    }

    var doubleTapModifierFlag: NSEvent.ModifierFlags? {
        guard isDoubleTapModifier else { return nil }
        switch carbonModifiers {
        case UInt32(cmdKey): return .command
        case UInt32(optionKey): return .option
        case UInt32(controlKey): return .control
        case UInt32(shiftKey): return .shift
        default: return nil
        }
    }

    var display: String {
        if isDoubleTapModifier {
            switch carbonModifiers {
            case UInt32(cmdKey): return "⌘⌘"
            case UInt32(optionKey): return "⌥⌥"
            case UInt32(controlKey): return "⌃⌃"
            case UInt32(shiftKey): return "⇧⇧"
            default: return "⌘⌘"
            }
        }
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyCodeNames.name(for: keyCode)
    }

    static func from(event: NSEvent) -> KeyCombo? {
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return KeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: carbon)
    }

    static func singleCarbonModifier(from flags: NSEvent.ModifierFlags) -> UInt32? {
        let masked = flags.intersection([.command, .option, .control, .shift])
        switch masked {
        case .command: return UInt32(cmdKey)
        case .option: return UInt32(optionKey)
        case .control: return UInt32(controlKey)
        case .shift: return UInt32(shiftKey)
        default: return nil
        }
    }
}

/// Pure state machine for detecting crisp double-taps of a single modifier key
/// (e.g., ⌘⌘ or ⌥⌥) from `.flagsChanged` events alone — requiring zero Input
/// Monitoring and zero Accessibility permissions on macOS.
struct DoubleTapModifierDetector {
    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    var maxTapDuration: TimeInterval = 0.28
    var maxInterTapGap: TimeInterval = 0.34

    private var activeModifier: NSEvent.ModifierFlags?
    private var activePressTime: TimeInterval?
    private var lastReleasedModifier: NSEvent.ModifierFlags?
    private var lastReleaseTime: TimeInterval?
    private var poisoned = false

    mutating func reset() {
        activeModifier = nil
        activePressTime = nil
        lastReleasedModifier = nil
        lastReleaseTime = nil
        poisoned = false
    }

    /// Cancels any in-progress modifier tap (e.g. when a regular key or mouse click occurs,
    /// or when a copy command changes the pasteboard).
    mutating func cancelInFlightTap() {
        let wasHoldingModifier = activeModifier != nil
        activeModifier = nil
        activePressTime = nil
        lastReleasedModifier = nil
        lastReleaseTime = nil
        poisoned = wasHoldingModifier
    }

    mutating func handleFlagsChanged(_ flags: NSEvent.ModifierFlags, at timestamp: TimeInterval) -> NSEvent.ModifierFlags? {
        let current = flags.intersection(Self.relevantModifiers)
        if current.isEmpty {
            defer {
                activeModifier = nil
                activePressTime = nil
                poisoned = false
            }
            guard !poisoned,
                  let mod = activeModifier,
                  let pressTime = activePressTime else {
                return nil
            }
            let duration = timestamp - pressTime
            guard duration >= 0, duration <= maxTapDuration else {
                lastReleasedModifier = nil
                lastReleaseTime = nil
                return nil
            }
            if let prevMod = lastReleasedModifier,
               let prevRelease = lastReleaseTime,
               prevMod == mod,
               pressTime - prevRelease >= 0,
               pressTime - prevRelease <= maxInterTapGap {
                lastReleasedModifier = nil
                lastReleaseTime = nil
                return mod
            }
            lastReleasedModifier = mod
            lastReleaseTime = timestamp
            return nil
        }

        // Only a single clean modifier counts; multi-modifier chords poison this sequence.
        guard let single = Self.singleModifier(from: current) else {
            cancelInFlightTap()
            return nil
        }

        if activeModifier == nil && !poisoned {
            activeModifier = single
            activePressTime = timestamp
        } else if activeModifier != single {
            cancelInFlightTap()
        }
        return nil
    }

    private static func singleModifier(from masked: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags? {
        switch masked {
        case .command, .option, .control, .shift:
            return masked
        default:
            return nil
        }
    }
}

enum KeyCodeNames {
    static func name(for code: UInt32) -> String {
        if let special = special[Int(code)] { return special }
        if let letter = letters[Int(code)] { return letter }
        if let number = numbers[Int(code)] { return number }
        if let other = others[Int(code)] { return other }
        return "键\(code)"
    }

    private static let letters: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z"
    ]

    private static let numbers: [Int: String] = [
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9"
    ]

    private static let special: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "esc",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←",
        kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"
    ]

    private static let others: [Int: String] = [
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
        kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`"
    ]
}

// MARK: - Shortcut center

/// Preview exposes only the opt-in clipboard shortcut; automated inspection is inert.
enum ShortcutRegistrationPolicy {
    static func allows(_ action: ShortcutAction, isPreview: Bool, isUIInspection: Bool) -> Bool {
        !isUIInspection && (!isPreview || action == .clipboard || action == .captureRegion)
    }
}

/// All side effects are explicit. An injected center never installs Carbon handlers,
/// reads defaults, or posts notifications unless its supplied boundaries do so.
/// A throwing register must not retain a registration; unregister releases a successful ID.
@MainActor
struct ShortcutCenterDependencies {
    var register: (KeyCombo, UInt32) throws -> Void
    var unregister: (UInt32) -> Void
    var load: () -> [ShortcutAction: KeyCombo]
    var persist: ([ShortcutAction: KeyCombo]) -> Void
    var installHandler: (@escaping @MainActor (UInt32) -> Void) throws -> Void
    var trigger: (ShortcutAction) -> Void
    var registrationAllowed: (ShortcutAction) -> Bool

    static var live: Self {
        let registrar = CarbonShortcutRegistrar()
        return Self(
            register: { try registrar.register($0, id: $1) },
            unregister: { registrar.unregister($0) },
            load: {
                var saved: [ShortcutAction: KeyCombo] = [:]
                for action in ShortcutAction.allCases {
                    if let data = UserDefaults.standard.data(forKey: "shortcut.\(action.rawValue)"),
                       let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) {
                        saved[action] = combo
                    }
                }
                return saved
            },
            persist: { combos in
                for (action, combo) in combos {
                    if let data = try? JSONEncoder().encode(combo) {
                        UserDefaults.standard.set(data, forKey: "shortcut.\(action.rawValue)")
                    }
                }
            },
            installHandler: { try registrar.installHandler($0) },
            trigger: { NotificationCenter.default.post(name: ShortcutCenter.didTrigger, object: $0) },
            registrationAllowed: {
                ShortcutRegistrationPolicy.allows($0, isPreview: RuntimeConfiguration.isPreview,
                                                  isUIInspection: RuntimeConfiguration.isUIInspection)
            }
        )
    }
}

private enum ShortcutRegistrationFailure: LocalizedError {
    case carbon(OSStatus)

    var errorDescription: String? {
        switch self {
        case .carbon: return "该快捷键已被其他应用占用，请更换组合键。"
        }
    }
}

@MainActor
private final class CarbonShortcutRegistrar {
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var doubleTapBindings: [UInt32: NSEvent.ModifierFlags] = [:]
    private var doubleTapDetector = DoubleTapModifierDetector()
    private var lastSeenPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var handler: EventHandlerRef?
    private var callback: (@MainActor (UInt32) -> Void)?

    func register(_ combo: KeyCombo, id: UInt32) throws {
        if let modifierFlag = combo.doubleTapModifierFlag {
            doubleTapBindings[id] = modifierFlag
            installDoubleTapMonitorsIfNeeded()
            return
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.carbonModifiers,
            EventHotKeyID(signature: 0x424E4348, id: id), // BNCH
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            if let ref { UnregisterEventHotKey(ref) }
            throw ShortcutRegistrationFailure.carbon(status)
        }
        references[id] = ref
    }

    func unregister(_ id: UInt32) {
        if let ref = references.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        if doubleTapBindings.removeValue(forKey: id) != nil, doubleTapBindings.isEmpty {
            removeDoubleTapMonitors()
        }
    }

    private func installDoubleTapMonitorsIfNeeded() {
        lastSeenPasteboardChangeCount = NSPasteboard.general.changeCount
        // Never request Input Monitoring: only include global .keyDown when Accessibility is
        // already trusted. Pasteboard changeCount + mouse clicks still guard repeated ⌘C / ⌘-click
        // even without Accessibility.
        var globalEvents: NSEvent.EventTypeMask = [
            .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        if AXIsProcessTrusted() {
            globalEvents.insert(.keyDown)
        }
        let localEvents: NSEvent.EventTypeMask = [
            .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        if globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalEvents) { [weak self] event in
                let type = event.type
                let flags = event.modifierFlags
                let timestamp = event.timestamp
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if type == .flagsChanged {
                        self.handleModifierFlags(flags, at: timestamp)
                    } else {
                        self.doubleTapDetector.cancelInFlightTap()
                    }
                }
            }
        }
        if localFlagsMonitor == nil {
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: localEvents) { [weak self] event in
                if event.type != .flagsChanged {
                    self?.doubleTapDetector.cancelInFlightTap()
                    return event
                }
                self?.handleModifierFlags(event.modifierFlags, at: event.timestamp)
                return event
            }
        }
    }

    private func removeDoubleTapMonitors() {
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        doubleTapDetector.reset()
    }

    private func handleModifierFlags(_ flags: NSEvent.ModifierFlags, at timestamp: TimeInterval) {
        let currentPasteboardCount = NSPasteboard.general.changeCount
        if currentPasteboardCount != lastSeenPasteboardChangeCount {
            lastSeenPasteboardChangeCount = currentPasteboardCount
            doubleTapDetector.cancelInFlightTap()
            // Still let a brand-new bare press start cleanly if this event is a press, not a release.
            if flags.intersection(DoubleTapModifierDetector.relevantModifiers).isEmpty {
                return
            }
        }
        guard let matched = doubleTapDetector.handleFlagsChanged(flags, at: timestamp) else { return }
        if let (id, _) = doubleTapBindings.first(where: { $0.value == matched }) {
            callback?(id)
        }
    }

    func installHandler(_ callback: @escaping @MainActor (UInt32) -> Void) throws {
        guard handler == nil else { return }
        self.callback = callback
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context -> OSStatus in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == 0x424E4348 else {
                return OSStatus(eventNotHandledErr)
            }
            let registrar = Unmanaged<CarbonShortcutRegistrar>.fromOpaque(context).takeUnretainedValue()
            let id = hotKeyID.id
            Task { @MainActor [weak registrar] in registrar?.callback?(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw ShortcutRegistrationFailure.carbon(status) }
    }

    deinit {
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let handler { RemoveEventHandler(handler) }
        for ref in references.values { UnregisterEventHotKey(ref) }
    }
}

@MainActor
final class ShortcutCenter: ObservableObject {
    static let shared = ShortcutCenter(dependencies: .live)
    static let didTrigger = Notification.Name("BenchShortcutTriggered")

    @Published private(set) var combos: [ShortcutAction: KeyCombo] = [:]
    @Published private(set) var registrationErrors: [ShortcutAction: String] = [:]

    var externalCombosProvider: (() -> [(title: String, combo: KeyCombo)])?

    private struct Registration {
        let id: UInt32
        let combo: KeyCombo
    }

    private let dependencies: ShortcutCenterDependencies
    private var registrations: [ShortcutAction: Registration] = [:]
    private var reverse: [UInt32: ShortcutAction] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false

    private var clipboardModuleActive = false
    private var captureModuleActive = false

    func setClipboardModuleActive(_ active: Bool) {
        clipboardModuleActive = active
        if active {
            apply(combos, actions: [.clipboard], persist: false)
        } else {
            // Remove dispatch first: an already queued Carbon callback must stay inert.
            if let registration = registrations.removeValue(forKey: .clipboard) {
                reverse[registration.id] = nil
                dependencies.unregister(registration.id)
            }
            registrationErrors[.clipboard] = nil
        }
    }

    func setCaptureModuleActive(_ active: Bool) {
        captureModuleActive = active
        if active {
            apply(combos, actions: [.captureRegion], persist: false)
        } else {
            if let registration = registrations.removeValue(forKey: .captureRegion) {
                reverse[registration.id] = nil
                dependencies.unregister(registration.id)
            }
            registrationErrors[.captureRegion] = nil
        }
    }

    private func registrationAllowed(for action: ShortcutAction) -> Bool {
        guard dependencies.registrationAllowed(action) else { return false }
        if action == .clipboard { return clipboardModuleActive }
        if action == .captureRegion { return captureModuleActive }
        return true
    }

    init(dependencies: ShortcutCenterDependencies) {
        self.dependencies = dependencies
        let saved = dependencies.load()
        for action in ShortcutAction.allCases { combos[action] = saved[action] ?? action.defaultCombo }
    }

    func combo(for action: ShortcutAction) -> KeyCombo {
        combos[action] ?? action.defaultCombo
    }

    func set(_ combo: KeyCombo, for action: ShortcutAction) {
        var desired = combos
        desired[action] = combo
        apply(desired, actions: [action], persist: true)
    }

    func reset(_ action: ShortcutAction) {
        set(action.defaultCombo, for: action)
    }

    func resetAll() {
        let defaults = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        apply(defaults, actions: ShortcutAction.allCases, persist: true)
    }

    func start() {
        for action in ShortcutAction.allCases { apply(combos, actions: [action], persist: false) }
    }

    /// Acquire every missing key before releasing any current key or saving anything.
    /// resetAll can reuse/reassign owned registrations (including cycles/swaps), avoiding
    /// unregister-then-register races. A failed acquisition releases only staged IDs.
    private func apply(_ desired: [ShortcutAction: KeyCombo], actions: [ShortcutAction], persist: Bool) {
        let external = externalCombosProvider?() ?? []
        for action in actions {
            guard let combo = desired[action] else { continue }
            if let other = ShortcutAction.allCases.first(where: { $0 != action && desired[$0] == combo }) {
                registrationErrors[action] = "快捷键已用于“\(other.title)”；原快捷键和已保存设置保持不变"
                return
            }
            if let conflict = external.first(where: { $0.combo == combo }) {
                registrationErrors[action] = "快捷键已用于“\(conflict.title)”；原快捷键和已保存设置保持不变"
                return
            }
        }

        var planned = registrations
        var staged: [Registration] = []
        for action in actions {
            guard registrationAllowed(for: action) else {
                planned[action] = nil
                continue
            }
            guard let combo = desired[action] else { continue }
            if let owned = registrations.first(where: { actions.contains($0.key) && $0.value.combo == combo }) {
                planned[action] = owned.value
                continue
            }
            do {
                if !handlerInstalled {
                    try dependencies.installHandler { [weak self] id in self?.handle(hotKeyID: id) }
                    handlerInstalled = true
                }
                let id = nextID
                nextID += 1
                try dependencies.register(combo, id)
                let registration = Registration(id: id, combo: combo)
                staged.append(registration)
                planned[action] = registration
            } catch {
                for registration in staged { dependencies.unregister(registration.id) }
                registrationErrors[action] = "\(error.localizedDescription)；操作未完成，原快捷键和已保存设置保持不变"
                return
            }
        }

        let retainedIDs = Set(planned.values.map(\.id))
        let retired = registrations.values.filter { !retainedIDs.contains($0.id) }
        // Switch dispatch before releasing old IDs so queued stale events cannot fire actions.
        registrations = planned
        reverse = Dictionary(uniqueKeysWithValues: planned.map { ($0.value.id, $0.key) })
        let changed = combos != desired
        combos = desired
        for action in actions { registrationErrors[action] = nil }
        for registration in retired { dependencies.unregister(registration.id) }
        if persist && changed { dependencies.persist(combos) }
    }

    private func handle(hotKeyID: UInt32) {
        guard let action = reverse[hotKeyID], registrationAllowed(for: action) else { return }
        dependencies.trigger(action)
    }
}

// MARK: - Recorder UI

struct ShortcutRecorder: View {
    @ObservedObject var center: ShortcutCenter
    let action: ShortcutAction

    @State private var recording = false
    @State private var hovering = false
    @State private var monitor: Any?
    @State private var recorderDoubleTap = DoubleTapModifierDetector()

    init(center: ShortcutCenter, action: ShortcutAction) {
        self.center = center
        self.action = action
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                toggleRecording()
            } label: {
                Text(recording ? "按键或双击修饰键…" : center.combo(for: action).display)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(recording ? BenchTheme.accent : BenchTheme.text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(minWidth: 74)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                recording
                                ? BenchTheme.accentSoft
                                : (hovering ? BenchTheme.rowHover : BenchTheme.controlTrack)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                recording
                                ? BenchTheme.accent.opacity(0.6)
                                : (hovering ? BenchTheme.accent.opacity(0.42) : BenchTheme.strokeStrong),
                                style: StrokeStyle(lineWidth: 0.85, dash: recording ? [3, 3] : [])
                            )
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)

            if recording {
                Button {
                    stopRecording()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(IconButtonStyle(size: 22))
            } else if center.registrationErrors[action] != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(BenchTheme.danger)
                    .help(center.registrationErrors[action] ?? "")
            }
        }
        .onDisappear { stopRecording() }
    }

    private func toggleRecording() {
        recording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        recording = true
        recorderDoubleTap.reset()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                if let matched = recorderDoubleTap.handleFlagsChanged(event.modifierFlags, at: event.timestamp),
                   let combo = KeyCombo.doubleTap(modifierFlag: matched) {
                    center.set(combo, for: action)
                    stopRecording()
                }
                return event
            }
            recorderDoubleTap.cancelInFlightTap()
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            if event.keyCode == UInt16(kVK_Delete) {
                // Delete alone clears; require a modifier otherwise.
                if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    stopRecording()
                    return nil
                }
            }
            if let combo = KeyCombo.from(event: event) {
                center.set(combo, for: action)
                stopRecording()
                return nil
            }
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        recorderDoubleTap.reset()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
