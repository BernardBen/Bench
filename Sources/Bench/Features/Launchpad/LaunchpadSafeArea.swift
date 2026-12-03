import Foundation

/// Only real screen reservations are used; no Dock preference parsing or process
/// control. Top menu-bar space is intentionally not reserved by the full-screen UI.
struct LaunchpadSafeArea: Equatable {
    var bottom: CGFloat = 0
    var left: CGFloat = 0
    var right: CGFloat = 0

    init(bottom: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0) {
        self.bottom = bottom.isFinite ? max(0, bottom) : 0
        self.left = left.isFinite ? max(0, left) : 0
        self.right = right.isFinite ? max(0, right) : 0
    }

    init(screen: CGRect, visible: CGRect) {
        self.init(bottom: visible.minY - screen.minY,
                  left: visible.minX - screen.minX,
                  right: screen.maxX - visible.maxX)
    }
}
