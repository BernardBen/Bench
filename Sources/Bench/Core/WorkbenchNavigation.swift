import Foundation

/// One source of truth for every menu/URL/sidebar route. Anchor requests have a
/// revision independent of selection so repeat-click, remount and return work.
struct WorkbenchNavigation: Equatable {
    private(set) var section: SettingsSection = .clipboard
    private(set) var anchorRevision: UInt64 = 0

    mutating func select(_ section: SettingsSection) {
        self.section = section.primarySection
        anchorRevision &+= 1
    }

    mutating func returnToSettings() { select(section) }

    mutating func open(_ destination: Destination) {
        switch destination {
        case .permissions: select(.permissions)
        case .shortcuts: select(.shortcuts)
        case .settings: returnToSettings()
        case .module(let module):
            switch module {
            case .clipboard: select(.clipboard)
            case .capture: select(.capture)
            case .mouse: select(.mouse)
            case .windowTiling: select(.windowTiling)
            case .battery: select(.battery)
            case .storage: select(.storage)
            }
        }
    }
}
