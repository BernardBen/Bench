import Foundation
import Carbon.HIToolbox

@MainActor
struct WindowTilingHotKeyDependencies {
    var register: (KeyCombo, UInt32) throws -> Void
    var unregister: (UInt32) -> Void
    var load: () -> [WindowTilingShortcutKind: KeyCombo]
    var persist: ([WindowTilingShortcutKind: KeyCombo]) -> Void
    var installHandler: (@escaping @MainActor (UInt32) -> Void) throws -> Void
    var trigger: (WindowTilingShortcutKind) -> Void
    var externalCombos: () -> [(title: String, combo: KeyCombo)]
    var registrationAllowed: () -> Bool

    init(
        register: @escaping (KeyCombo, UInt32) throws -> Void,
        unregister: @escaping (UInt32) -> Void,
        load: @escaping () -> [WindowTilingShortcutKind: KeyCombo],
        persist: @escaping ([WindowTilingShortcutKind: KeyCombo]) -> Void,
        installHandler: @escaping (@escaping @MainActor (UInt32) -> Void) throws -> Void,
        trigger: @escaping (WindowTilingShortcutKind) -> Void,
        externalCombos: @escaping () -> [(title: String, combo: KeyCombo)],
        registrationAllowed: @escaping () -> Bool
    ) {
        self.register = register
        self.unregister = unregister
        self.load = load
        self.persist = persist
        self.installHandler = installHandler
        self.trigger = trigger
        self.externalCombos = externalCombos
        self.registrationAllowed = registrationAllowed
    }

    static var live: Self {
        let registrar = CarbonWindowHotKeyRegistrar()
        return Self(
            register: { try registrar.register($0, id: $1) },
            unregister: { registrar.unregister($0) },
            load: {
                var saved: [WindowTilingShortcutKind: KeyCombo] = [:]
                for kind in WindowTilingShortcutKind.allCases {
                    if let data = UserDefaults.standard.data(forKey: "windowTiling.shortcut.\(kind.rawValue)"),
                       let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) {
                        saved[kind] = combo
                    }
                }
                return saved
            },
            persist: { combos in
                for (kind, combo) in combos {
                    if let data = try? JSONEncoder().encode(combo) {
                        UserDefaults.standard.set(data, forKey: "windowTiling.shortcut.\(kind.rawValue)")
                    }
                }
            },
            installHandler: { try registrar.installHandler($0) },
            trigger: { _ in },
            externalCombos: {
                ShortcutAction.allCases.map { ($0.title, ShortcutCenter.shared.combo(for: $0)) }
            },
            registrationAllowed: { !RuntimeConfiguration.isUIInspection }
        )
    }
}

private enum WindowTilingHotKeyFailure: LocalizedError {
    case carbon(OSStatus)

    var errorDescription: String? {
        switch self {
        case .carbon:
            return "该快捷键已被其他应用占用，请更换组合键。"
        }
    }
}

@MainActor
private final class CarbonWindowHotKeyRegistrar {
    private static let signature: OSType = 0x42574E44 // BWND
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var callback: (@MainActor (UInt32) -> Void)?

    func register(_ combo: KeyCombo, id: UInt32) throws {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            if let ref { UnregisterEventHotKey(ref) }
            throw WindowTilingHotKeyFailure.carbon(status)
        }
        references[id] = ref
    }

    func unregister(_ id: UInt32) {
        if let ref = references.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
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
            guard status == noErr, hotKeyID.signature == CarbonWindowHotKeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let registrar = Unmanaged<CarbonWindowHotKeyRegistrar>.fromOpaque(context).takeUnretainedValue()
            let id = hotKeyID.id
            Task { @MainActor [weak registrar] in registrar?.callback?(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw WindowTilingHotKeyFailure.carbon(status) }
    }

    deinit {
        if let handler { RemoveEventHandler(handler) }
        for ref in references.values { UnregisterEventHotKey(ref) }
    }
}

@MainActor
final class WindowTilingHotKeys: ObservableObject {
    @Published private(set) var combos: [WindowTilingShortcutKind: KeyCombo]
    @Published private(set) var registrationErrors: [WindowTilingShortcutKind: String] = [:]
    @Published private(set) var registeredCount: Int = 0

    var totalActionCount: Int { WindowTilingShortcutKind.allCases.count }
    var pickerCombo: KeyCombo { combo(for: .splitPicker) }
    var restoreCombo: KeyCombo { combo(for: .restoreSplit) }

    var onTrigger: ((WindowTilingShortcutKind) -> Void)?

    private struct Registration: Equatable {
        let id: UInt32
        let combo: KeyCombo
    }

    private let dependencies: WindowTilingHotKeyDependencies
    private var registrations: [WindowTilingShortcutKind: Registration] = [:]
    private var reverse: [UInt32: WindowTilingShortcutKind] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    private(set) var isActive = false
    private var recordingSuspended = false

    init(dependencies: WindowTilingHotKeyDependencies) {
        self.dependencies = dependencies
        let saved = dependencies.load()
        var initial: [WindowTilingShortcutKind: KeyCombo] = [:]
        for kind in WindowTilingShortcutKind.allCases {
            initial[kind] = saved[kind] ?? kind.defaultCombo
        }
        self.combos = initial
    }

    func combo(for kind: WindowTilingShortcutKind) -> KeyCombo {
        combos[kind] ?? kind.defaultCombo
    }

    func setActive(_ active: Bool) {
        if active {
            guard dependencies.registrationAllowed() else { return }
            isActive = true
            registerAllActiveActions()
        } else {
            isActive = false
            unregisterActiveRegistrations(clearErrors: true)
        }
    }

    func setRecordingSuspended(_ suspended: Bool) {
        guard recordingSuspended != suspended else { return }
        recordingSuspended = suspended
        if suspended {
            unregisterActiveRegistrations(clearErrors: false)
        } else if isActive {
            registerAllActiveActions()
        }
    }

    private func registerAllActiveActions() {
        guard canRegister() else { return }
        // Register each action independently so one OS-reserved binding does not block the other.
        for kind in WindowTilingShortcutKind.allCases {
            _ = apply(combos, kinds: [kind], persist: false)
        }
    }

    private func unregisterActiveRegistrations(clearErrors: Bool) {
        reverse.removeAll()
        let retired = Array(registrations.values)
        registrations.removeAll()
        registeredCount = 0
        for registration in retired {
            dependencies.unregister(registration.id)
        }
        if clearErrors {
            registrationErrors.removeAll()
        }
    }

    func set(_ combo: KeyCombo, for kind: WindowTilingShortcutKind) {
        var desired = combos
        desired[kind] = combo
        _ = apply(desired, kinds: [kind], persist: true)
    }

    func reset(_ kind: WindowTilingShortcutKind) {
        set(kind.defaultCombo, for: kind)
    }

    func resetAll() {
        let defaults = Dictionary(uniqueKeysWithValues: WindowTilingShortcutKind.allCases.map { ($0, $0.defaultCombo) })
        _ = apply(defaults, kinds: WindowTilingShortcutKind.allCases, persist: true)
    }

    private func canRegister() -> Bool {
        isActive && !recordingSuspended && dependencies.registrationAllowed()
    }

    @discardableResult
    private func apply(
        _ desired: [WindowTilingShortcutKind: KeyCombo],
        kinds: [WindowTilingShortcutKind],
        persist: Bool
    ) -> Bool {
        let external = dependencies.externalCombos()

        for kind in kinds {
            guard let combo = desired[kind] else { continue }
            if let other = WindowTilingShortcutKind.allCases.first(where: { $0 != kind && desired[$0] == combo }) {
                registrationErrors[kind] = "快捷键已用于“\(other.title)”；原快捷键和已保存设置保持不变"
                return false
            }
            if let conflict = external.first(where: { $0.combo == combo }) {
                registrationErrors[kind] = "快捷键与全局“\(conflict.title)”冲突；原快捷键和已保存设置保持不变"
                return false
            }
        }

        var planned = registrations
        var staged: [Registration] = []

        func ensureHandlerAndRegister(_ combo: KeyCombo) throws -> Registration {
            if !handlerInstalled {
                try dependencies.installHandler { [weak self] id in self?.handle(hotKeyID: id) }
                handlerInstalled = true
            }
            let id = nextID
            nextID += 1
            try dependencies.register(combo, id)
            let reg = Registration(id: id, combo: combo)
            staged.append(reg)
            return reg
        }

        for kind in kinds {
            guard canRegister() else {
                planned[kind] = nil
                continue
            }
            guard let combo = desired[kind] else { continue }
            if let owned = registrations.first(where: { kinds.contains($0.key) && $0.value.combo == combo })?.value {
                planned[kind] = owned
            } else {
                do {
                    planned[kind] = try ensureHandlerAndRegister(combo)
                } catch {
                    for reg in staged { dependencies.unregister(reg.id) }
                    registrationErrors[kind] = "\(error.localizedDescription)；操作未完成，原快捷键和已保存设置保持不变"
                    return false
                }
            }
        }

        let retainedIDs = Set(planned.values.map(\.id))
        let retired = registrations.values.filter { !retainedIDs.contains($0.id) }

        // Switch dispatch before releasing old IDs so queued callbacks stay inert.
        registrations = planned
        reverse = Dictionary(uniqueKeysWithValues: planned.map { ($0.value.id, $0.key) })
        registeredCount = registrations.count

        let combosChanged = combos != desired
        combos = desired
        for kind in kinds { registrationErrors[kind] = nil }
        for reg in retired { dependencies.unregister(reg.id) }

        if persist && combosChanged { dependencies.persist(combos) }
        return true
    }

    private func handle(hotKeyID: UInt32) {
        guard canRegister() else { return }
        guard let kind = reverse[hotKeyID] else { return }
        dependencies.trigger(kind)
        onTrigger?(kind)
    }
}
