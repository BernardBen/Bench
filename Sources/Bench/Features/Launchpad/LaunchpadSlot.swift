import Foundation

/// Rectangles of one immutable slot. cellFrame is grid-local; iconFrame and
/// labelFrame are cell-local. Empty slots remain in the table without hit targets.
struct LaunchpadSlot: Identifiable, Equatable {
    let index: Int
    let cellFrame: CGRect
    let iconFrame: CGRect
    let labelFrame: CGRect
    var id: Int { index }

    var iconFrameInGrid: CGRect { iconFrame.offsetBy(dx: cellFrame.minX, dy: cellFrame.minY) }
    var labelFrameInGrid: CGRect { labelFrame.offsetBy(dx: cellFrame.minX, dy: cellFrame.minY) }
}

/// Display policy is shared by the actual text renderer and tests. Embedded
/// newlines/tabs become spaces, never additional rows. Preserve original name for
/// accessibility; use a tooltip to expose long names without changing layout.
enum LaunchpadTitlePolicy {
    static let lineLimit = 1
    static func displayText(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
