import Foundation

/// Pure, top-left-local geometry for a complete seven-column, five-row page.
///
/// The legacy screen scale (96-point icons at 1440 × 900) is a preference, not
/// a minimum. First reserve the search and Dock-aware indicator, then fit all
/// 35 slots in the remaining viewport. Preserve the preferred icon size and
/// horizontal center pitch by reducing the row gaps from 18 to 8 scaled points
/// before reducing any content. If even the minimum gaps do not fit, apply one
/// common fit factor to icons, labels, padding, and horizontal pitch. Finally
/// use as much of the preferred row gap as the fitted viewport can accommodate.
///
/// Fit width is symmetric about the physical screen center, even with a Dock
/// on only one side; safe-area asymmetry must not silently shift the columns.
/// The single-line, five-row template is positioned once inside the viewport.
/// Its position never depends on a page's app count, names, or intrinsic sizes.
struct LaunchpadLayout: Equatable {
    static let columnCount = 7
    static let rowCount = 5
    static let slotCount = columnCount * rowCount

    /// Exactly 35 positions, even on an empty or short page. The renderer does
    /// not ask text or images for their preferred layout size.
    var slots: [LaunchpadSlot] {
        (0..<Self.slotCount).map { index in
            let cell = CGRect(x: CGFloat(index % Self.columnCount) * columnPitch,
                              y: CGFloat(index / Self.columnCount) * (cellHeight + rowSpacing),
                              width: cellWidth, height: cellHeight)
            let icon = CGRect(x: (cellWidth - iconSize) / 2, y: cellVerticalPadding,
                              width: iconSize, height: iconSize)
            let label = CGRect(x: (cellWidth - labelWidth) / 2, y: icon.maxY + iconLabelSpacing,
                               width: labelWidth, height: labelHeight)
            return LaunchpadSlot(index: index, cellFrame: cell, iconFrame: icon, labelFrame: label)
        }
    }

    var labelFontSize: CGFloat { 13.5 * scale }

    let size: CGSize
    let bottomDockInset: CGFloat
    let leftInset: CGFloat
    let rightInset: CGFloat

    /// Final content scale, including any viewport fit below the legacy 0.82.
    let scale: CGFloat
    let iconSize: CGFloat
    let labelWidth: CGFloat
    let labelHeight: CGFloat
    let iconLabelSpacing: CGFloat
    /// Padding on each of the top and bottom edges of a cell.
    let cellVerticalPadding: CGFloat
    let cellWidth: CGFloat
    let columnSpacing: CGFloat
    let columnPitch: CGFloat
    let rowSpacing: CGFloat
    let cellHeight: CGFloat
    let gridWidth: CGFloat
    let gridHeight: CGFloat

    let searchFrame: CGRect
    /// Complete 35-slot template, centered horizontally on the physical screen
    /// and vertically in the viewport. It is never centered by occupied content.
    let gridFrame: CGRect
    /// Side-safe bounds below search and above the Dock-aware indicator.
    /// Impossible inputs can leave zero width or height; no scrolling is used.
    let gridViewportFrame: CGRect

    // Compatibility diagnostics while callers migrate off overflow routing.
    // Positive viewports fit by construction. A zero-area viewport cannot
    // display a page, and collapses its content rather than enabling scrolling.
    let verticalOverflow: CGFloat
    let horizontalOverflow: CGFloat
    var requiresVerticalScrolling: Bool { false }
    var requiresHorizontalScrolling: Bool { false }

    private let indicatorTop: CGFloat

    init(
        size: CGSize,
        bottomDockInset: CGFloat = 0,
        leftInset: CGFloat = 0,
        rightInset: CGFloat = 0
    ) {
        // Invalid dimensions/insets become zero. Side insets cannot extend past
        // the screen; a large finite Dock inset remains authoritative. Keeping
        // the fixed search/indicator anchors makes impossible bounds explicit.
        let width = Self.nonnegativeFinite(size.width)
        let height = Self.nonnegativeFinite(size.height)
        let dock = Self.nonnegativeFinite(bottomDockInset)
        let left = min(width, Self.nonnegativeFinite(leftInset))
        let right = min(width, Self.nonnegativeFinite(rightInset))
        self.size = CGSize(width: width, height: height)
        self.bottomDockInset = dock
        self.leftInset = left
        self.rightInset = right

        // Subtract before doubling so even greatestFiniteMagnitude stays
        // finite. Width outside this symmetric region is intentionally unused.
        let centeredSafeWidth = 2 * max(0, width / 2 - max(left, right))
        let searchWidth = min(260, centeredSafeWidth)
        let searchFrame = CGRect(
            x: width / 2 - searchWidth / 2, y: 10,
            width: searchWidth, height: 34
        )
        let gridTop = searchFrame.maxY + 8
        let indicatorBottomInset = max(75, dock + 12)
        let indicatorTop = height - indicatorBottomInset - 18
        let viewportHeight = max(0, indicatorTop - 12 - gridTop)

        let raw = min(width / 1440, height / 900)
        let preferredScale = min(max(raw, 0.82), 1.65)
        let preferredIcon = 96 * preferredScale
        // The old 96-point label floor applies before fitting, never afterward.
        let preferredLabelWidth = max(96, 1.15 * preferredIcon)
        let legacyGap = 56 * preferredScale
        let legacyGrid = min(max(720, width - 64), 1120 * min(preferredScale, 1.4))
        let legacyCell = (legacyGrid - 6 * legacyGap) / 7
        let preferredPitch = (legacyGrid + legacyGap) / 7
        let preferredCellWidth = max(preferredIcon, max(preferredLabelWidth, legacyCell))
        let preferredGridWidth = 6 * preferredPitch + preferredCellWidth

        // One fixed line, matching the accepted first page. Long names truncate;
        // they cannot increase a row, change grid centering, or affect another page.
        let preferredLabelHeight = ceil((13.5 * preferredScale) * 1.25)
        let preferredCellHeight = preferredIcon + 9 * preferredScale
            + preferredLabelHeight + 8 * preferredScale
        let minimumGridHeight = 5 * preferredCellHeight + 4 * 8 * preferredScale
        let fit = min(1, min(centeredSafeWidth / preferredGridWidth,
                             viewportHeight / minimumGridHeight))
        let scale = preferredScale * fit
        let iconSize = preferredIcon * fit
        let labelWidth = preferredLabelWidth * fit
        let labelHeight = preferredLabelHeight * fit
        let cellWidth = preferredCellWidth * fit
        let columnPitch = preferredPitch * fit
        let cellHeight = preferredCellHeight * fit
        let rowSpacing = min(18 * scale, max(8 * scale, (viewportHeight - 5 * cellHeight) / 4))
        let gridWidth = 6 * columnPitch + cellWidth
        let gridHeight = 5 * cellHeight + 4 * rowSpacing
        self.scale = scale
        self.iconSize = iconSize
        self.labelWidth = labelWidth
        self.labelHeight = labelHeight
        self.iconLabelSpacing = 9 * scale
        self.cellVerticalPadding = 4 * scale
        self.cellWidth = cellWidth
        self.columnSpacing = columnPitch - cellWidth
        self.columnPitch = columnPitch
        self.rowSpacing = rowSpacing
        self.cellHeight = cellHeight
        self.gridWidth = gridWidth
        self.gridHeight = gridHeight

        let gridFrame = CGRect(
            x: width / 2 - gridWidth / 2,
            y: gridTop + max(0, viewportHeight - gridHeight) / 2,
            width: gridWidth, height: gridHeight
        )
        self.searchFrame = searchFrame
        self.gridFrame = gridFrame
        self.gridViewportFrame = CGRect(
            x: left, y: gridTop,
            width: max(0, width - left - right), height: viewportHeight
        )
        self.indicatorTop = indicatorTop
        // Floating-point roundoff is not a content overflow. A degenerate safe
        // area excluding the physical center can still report a horizontal
        // excursion of the collapsed grid, but never requests a scroll view.
        self.verticalOverflow = Self.overflow(gridHeight - viewportHeight)
        self.horizontalOverflow = Self.overflow(left - gridFrame.minX)
            + Self.overflow(gridFrame.maxX - (width - right))
    }

    /// The legacy 75-point bottom anchor is retained through a 63-point Dock
    /// inset. Larger insets leave 12 points below the indicator. On impossible
    /// tiny bounds this fixed anchor can lie outside the screen; the content
    /// scale then becomes zero rather than pretending a page can be displayed.
    func indicatorFrame(pageCount: Int) -> CGRect {
        let metrics = LaunchpadIndicatorMetrics(pageCount: pageCount)
        return CGRect(
            x: size.width / 2 - metrics.width / 2, y: indicatorTop,
            width: metrics.width, height: metrics.height
        )
    }

    private static func nonnegativeFinite(_ value: CGFloat) -> CGFloat {
        value.isFinite ? max(0, value) : 0
    }

    private static func overflow(_ value: CGFloat) -> CGFloat {
        value > 0.000001 ? value : 0
    }
}
