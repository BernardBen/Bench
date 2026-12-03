import Foundation
import Testing
@testable import Bench

struct LaunchpadLayoutTests {
    private let screens = [
        CGSize(width: 1440, height: 900),
        CGSize(width: 1920, height: 1080),
        CGSize(width: 1920, height: 1200),
        CGSize(width: 2560, height: 1440),
        CGSize(width: 1280, height: 800),
        CGSize(width: 1024, height: 768),
        CGSize(width: 800, height: 600)
    ]
    private let dockInsets: [CGFloat] = [0, 64, 120, 180]
    private let sideInsets: [(CGFloat, CGFloat)] = [(0, 0), (100, 0), (0, 100), (100, 100)]

    @Test func all35SlotsFitEverySupportedScreenAndDockConfiguration() {
        #expect(LaunchpadLayout.columnCount == 7)
        #expect(LaunchpadLayout.rowCount == 5)
        for size in screens {
            for dock in dockInsets {
                for (left, right) in sideInsets {
                    let layout = LaunchpadLayout(size: size, bottomDockInset: dock,
                                                 leftInset: left, rightInset: right)
                    let frames = slots(layout)
                    #expect(frames.count == 35)
                    #expect(layout.scale > 0)
                    #expect(layout.gridWidth <= size.width - 2 * max(left, right) + 0.000001)
                    #expect(layout.gridHeight <= layout.gridViewportFrame.height + 0.000001)
                    #expect(contains(layout.gridViewportFrame, layout.gridFrame))
                    #expect(frames.allSatisfy { contains(layout.gridViewportFrame, $0) })
                    #expect(layout.verticalOverflow == 0)
                    #expect(layout.horizontalOverflow == 0)
                    #expect(!layout.requiresVerticalScrolling)
                    #expect(!layout.requiresHorizontalScrolling)
                    #expect(close(layout.gridFrame.midX, size.width / 2))
                    #expect(close(layout.gridFrame.minY,
                                  layout.gridViewportFrame.minY + (layout.gridViewportFrame.height - layout.gridHeight) / 2))
                    #expect(close(frames[34].maxY, layout.gridFrame.maxY))
                    #expect(close(frames[34].maxX, layout.gridFrame.maxX))
                }
            }
        }
    }

    @Test func contentUsesOneUniformFitFactorIncludingLabelsAndPadding() {
        // Independent preferred-size anchors, before viewport fitting. The
        // narrow-screen 96-point label floor must scale down with everything.
        let cases: [(CGSize, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (CGSize(width: 1440, height: 900), 1, 168, 112, 17),
            (CGSize(width: 1920, height: 1080), 1.2, 201.6, 134.4, 21),
            (CGSize(width: 1920, height: 1200), 4.0 / 3, 224, 448.0 / 3, 23),
            (CGSize(width: 2560, height: 1440), 1.6, 236.8, 176.64, 27),
            (CGSize(width: 1280, height: 800), 8.0 / 9, 448.0 / 3, 896.0 / 9, 15),
            (CGSize(width: 1024, height: 768), 0.82, 137.76, 96, 14),
            (CGSize(width: 800, height: 600), 0.82, 781.92 / 7, 96, 14)
        ]
        for (size, preferredScale, preferredPitch, preferredCellWidth, preferredLabelHeight) in cases {
            for dock in dockInsets {
                for (left, right) in sideInsets {
                    let layout = LaunchpadLayout(size: size, bottomDockInset: dock,
                                                 leftInset: left, rightInset: right)
                    let fit = layout.scale / preferredScale
                    #expect(fit > 0 && fit <= 1)
                    #expect(close(layout.iconSize, 96 * layout.scale))
                    #expect(close(layout.columnPitch, preferredPitch * fit))
                    #expect(close(layout.cellWidth, preferredCellWidth * fit))
                    #expect(close(layout.labelWidth, max(96, 1.15 * 96 * preferredScale) * fit))
                    #expect(close(layout.labelHeight, preferredLabelHeight * fit))
                    #expect(close(layout.iconLabelSpacing, 9 * layout.scale))
                    #expect(close(layout.cellVerticalPadding, 4 * layout.scale))
                    #expect(close(layout.cellHeight, layout.iconSize + layout.iconLabelSpacing
                                  + layout.labelHeight + 2 * layout.cellVerticalPadding))
                    #expect(close(layout.columnSpacing + layout.cellWidth, layout.columnPitch))
                    #expect(close(layout.gridWidth, 6 * layout.columnPitch + layout.cellWidth))
                    #expect(close(layout.gridHeight, 5 * layout.cellHeight + 4 * layout.rowSpacing))
                    #expect(layout.labelHeight + 0.000001 >= 1.25 * 13.5 * layout.scale)
                    #expect(layout.labelHeight <= 1.25 * 13.5 * layout.scale + 1.000001)
                }
            }
        }
    }

    @Test func rowGapsCompressBeforeIconsAndFitNeverShrinksMoreThanNecessary() {
        for size in screens {
            for dock in dockInsets {
                for (left, right) in sideInsets {
                    let layout = LaunchpadLayout(size: size, bottomDockInset: dock,
                                                 leftInset: left, rightInset: right)
                    let preferredScale = min(max(min(size.width / 1440, size.height / 900), 0.82), 1.65)
                    #expect(layout.scale <= preferredScale)
                    #expect(layout.rowSpacing + 0.000001 >= 8 * layout.scale)
                    #expect(layout.rowSpacing <= 18 * layout.scale + 0.000001)
                    if layout.scale < preferredScale - 0.000001 {
                        let widthBound = close(layout.gridWidth, size.width - 2 * max(left, right))
                        let heightBound = close(layout.gridHeight, layout.gridViewportFrame.height)
                            && close(layout.rowSpacing, 8 * layout.scale)
                        // A smaller icon is justified only by an active width
                        // limit or the height limit with minimum safe row gaps.
                        #expect(widthBound || heightBound)
                    } else {
                        #expect(close(layout.iconSize, 96 * preferredScale))
                    }
                    if layout.rowSpacing < 18 * layout.scale - 0.000001 {
                        #expect(close(layout.gridHeight, layout.gridViewportFrame.height))
                    }
                }
            }
        }

        let baseline = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        #expect(close(baseline.scale, 1))
        #expect(close(baseline.iconSize, 96))
        #expect(close(baseline.columnPitch, 168))
        #expect(close(baseline.cellHeight + baseline.rowSpacing, 148))
        #expect(close(baseline.gridHeight, 722))
        #expect(close(baseline.gridFrame.minY, 62.5))
        #expect(close(baseline.slots[0].iconFrameInGrid.midY + baseline.gridFrame.minY, 114.5))
        for (size, icon, pitch) in [
            (CGSize(width: 1920, height: 1200), CGFloat(128), CGFloat(224)),
            (CGSize(width: 2560, height: 1440), CGFloat(153.6), CGFloat(236.8))
        ] {
            let layout = LaunchpadLayout(size: size)
            #expect(close(layout.iconSize, icon))
            #expect(close(layout.columnPitch, pitch))
            #expect(close(layout.rowSpacing, 18 * layout.scale))
        }
        let roomy = LaunchpadLayout(size: CGSize(width: 1440, height: 1200))
        #expect(roomy.scale == 1)
        #expect(roomy.rowSpacing == 18)
        #expect(roomy.gridHeight == 722)
    }

    @Test func everyCellKeepsOneLinePaddingAndNonoverlappingNeighbors() {
        for size in screens {
            for dock in dockInsets {
                let layout = LaunchpadLayout(size: size, bottomDockInset: dock, leftInset: 100)
                let frames = slots(layout)
                #expect(layout.cellWidth + 0.000001 >= layout.iconSize)
                #expect(layout.cellWidth + 0.000001 >= layout.labelWidth)
                #expect(layout.columnSpacing > 0)
                #expect(layout.rowSpacing > 0)
                for index in frames.indices {
                    let cell = frames[index]
                    let icon = CGRect(x: cell.midX - layout.iconSize / 2,
                                      y: cell.minY + layout.cellVerticalPadding,
                                      width: layout.iconSize, height: layout.iconSize)
                    let label = CGRect(x: cell.midX - layout.labelWidth / 2,
                                       y: icon.maxY + layout.iconLabelSpacing,
                                       width: layout.labelWidth, height: layout.labelHeight)
                    #expect(contains(cell, icon))
                    #expect(contains(cell, label))
                    #expect(close(cell.maxY - label.maxY, layout.cellVerticalPadding))
                    if index % 7 < 6 {
                        #expect(!cell.intersects(frames[index + 1]))
                        #expect(close(frames[index + 1].minX - cell.maxX, layout.columnSpacing))
                    }
                    if index < 28 {
                        #expect(!cell.intersects(frames[index + 7]))
                        #expect(close(frames[index + 7].minY - cell.maxY, layout.rowSpacing))
                    }
                }
            }
        }
    }

    @Test func fixedFiveRowTemplateDoesNotRecenterEmptyShortOrFullPages() {
        for size in screens {
            let layout = LaunchpadLayout(size: size, bottomDockInset: 180, rightInset: 100)
            let reservedSlots = slots(layout)
            for count in [0, 1, 7, 8, 28, 34, 35] {
                // Occupancy is deliberately not an initializer input. Filtering
                // or switching to a short page cannot move the reserved slots.
                let occupied = Array(reservedSlots.prefix(count))
                #expect(occupied.count == count)
                #expect(reservedSlots.count == 35)
                #expect(reservedSlots[0].minY == layout.gridFrame.minY)
                #expect(close(reservedSlots[28].minY,
                              layout.gridFrame.minY + 4 * (layout.cellHeight + layout.rowSpacing)))
                #expect(close(reservedSlots[34].maxY, layout.gridFrame.maxY))
                #expect(occupied.allSatisfy { contains(layout.gridViewportFrame, $0) })
            }
        }
    }

    @Test func sideDocksFitSymmetricallyWithoutMovingThePhysicalCenter() {
        for size in screens {
            let baseline = LaunchpadLayout(size: size)
            let left = LaunchpadLayout(size: size, leftInset: 100)
            let right = LaunchpadLayout(size: size, rightInset: 100)
            #expect(left.gridFrame == right.gridFrame)
            #expect(left.searchFrame == right.searchFrame)
            #expect(left.scale <= baseline.scale)
            #expect(close(left.gridFrame.midX, size.width / 2))
            for column in 0..<7 {
                let center = left.gridFrame.minX + left.cellWidth / 2 + CGFloat(column) * left.columnPitch
                #expect(close(center, size.width / 2 + CGFloat(column - 3) * left.columnPitch))
            }
        }
        let size = CGSize(width: 1024, height: 768)
        let dock = LaunchpadLayout(size: size, leftInset: 100)
        #expect(close(dock.gridWidth, 824))
        #expect(close(dock.gridFrame.minX, 100))
        #expect(close(dock.gridFrame.maxX, 924))
        #expect(dock.gridViewportFrame.minX == 100)
        #expect(dock.gridViewportFrame.width == 924)

        let narrow = LaunchpadLayout(size: CGSize(width: 500, height: 900), leftInset: 175, rightInset: 20)
        #expect(narrow.searchFrame.width == 150)
        #expect(narrow.searchFrame.minX == 175)
        #expect(close(narrow.gridWidth, 150))
        #expect(close(narrow.gridFrame.midX, 250))
        #expect(narrow.labelWidth < 96)
        #expect(slots(narrow).allSatisfy { contains(narrow.gridViewportFrame, $0) })
    }

    @Test func dockInsetsReduceAvailableSpaceWithoutChangingTopAnchors() {
        for size in screens {
            var previous = LaunchpadLayout(size: size)
            for dock in dockInsets {
                let layout = LaunchpadLayout(size: size, bottomDockInset: dock)
                #expect(layout.searchFrame == previous.searchFrame)
                #expect(layout.gridViewportFrame.minY == previous.gridViewportFrame.minY)
                #expect(close(layout.gridFrame.midY, layout.gridViewportFrame.midY))
                #expect(layout.scale <= previous.scale)
                #expect(layout.gridViewportFrame.height <= previous.gridViewportFrame.height)
                #expect(layout.gridHeight <= layout.gridViewportFrame.height + 0.000001)
                previous = layout
            }
        }
    }

    @Test func searchGridAndIndicatorStaySeparatedWithOriginalBottomAnchors() {
        for size in screens {
            for inset in [CGFloat(-10), 0, 32, 63, 64, 120, 180] {
                let layout = LaunchpadLayout(size: size, bottomDockInset: inset, leftInset: 40, rightInset: 100)
                let search = layout.searchFrame
                let viewport = layout.gridViewportFrame
                let indicator = layout.indicatorFrame(pageCount: 4)
                #expect(search == CGRect(x: size.width / 2 - 130, y: 10, width: 260, height: 34))
                #expect(viewport.minX == 40)
                #expect(viewport.width == size.width - 140)
                #expect(viewport.minY == search.maxY + 8)
                #expect(close(viewport.maxY + 12, indicator.minY))
                #expect(!search.intersects(viewport))
                #expect(!viewport.intersects(indicator))
                #expect(!search.intersects(indicator))
                #expect(indicator.height == 18)
                #expect(indicator.midX == size.width / 2)
                #expect(size.height - indicator.maxY == max(75, max(0, inset) + 12))
                let origin = CGPoint(x: -1920, y: -200)
                let screen = layout.indicatorScreenFrame(pageCount: 4, screenOrigin: origin)
                #expect(screen.origin.x == origin.x + indicator.minX)
                #expect(screen.origin.y == origin.y + size.height - indicator.maxY)
                #expect(screen.size == indicator.size)
            }
        }
    }

    @Test func indicatorWidthsAndExtremePageCountsRemainUnchanged() {
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        #expect(layout.indicatorFrame(pageCount: 3).width == 48)
        #expect(layout.indicatorFrame(pageCount: 4).width == 61)
        for count in [Int.min, -1, 0, 1] {
            #expect(layout.indicatorFrame(pageCount: count).width == 22)
        }
        for count in [1, 3, 4, 35, Int.max] {
            let frame = layout.indicatorFrame(pageCount: count)
            #expect(frame.width > 0 && frame.width.isFinite)
            #expect(frame.origin.x.isFinite)
            #expect(frame.minY == 807)
            #expect(frame.height == 18)
            if count < Int.max { #expect(frame.midX == 720) }
        }
    }

    @Test func tinyPositiveViewportsFitWithoutAnyHardIconOrLabelFloor() {
        for size in [CGSize(width: 1, height: 200), CGSize(width: 10, height: 158),
                     CGSize(width: 1e-12, height: 900), CGSize(width: 500, height: 300)] {
            let layout = LaunchpadLayout(size: size)
            #expect(layout.gridViewportFrame.width > 0)
            #expect(layout.gridViewportFrame.height > 0)
            #expect(layout.scale > 0 && layout.scale < 0.82)
            #expect(layout.iconSize < 96 * 0.82)
            #expect(layout.labelWidth < 96)
            #expect(slots(layout).allSatisfy { contains(layout.gridViewportFrame, $0) })
            #expect(layout.verticalOverflow == 0)
            #expect(layout.horizontalOverflow == 0)
            #expect(scalars(layout).allSatisfy { $0.isFinite })
        }
    }

    @Test func impossibleZeroViewportsCollapseContentButKeepAnchorDiagnostics() {
        for size in [CGSize.zero, CGSize(width: 1, height: 1), CGSize(width: 800, height: 100)] {
            let layout = LaunchpadLayout(size: size)
            #expect(layout.gridViewportFrame.height == 0)
            #expect(layout.scale == 0)
            #expect(layout.iconSize == 0)
            #expect(layout.labelWidth == 0)
            #expect(layout.labelHeight == 0)
            #expect(layout.gridWidth == 0)
            #expect(layout.gridHeight == 0)
            #expect(layout.verticalOverflow == 0)
            #expect(!layout.requiresVerticalScrolling)
            #expect(!layout.requiresHorizontalScrolling)
            #expect(scalars(layout).allSatisfy { $0.isFinite })
        }
        let tiny = LaunchpadLayout(size: CGSize(width: 1, height: 1))
        #expect(tiny.searchFrame == CGRect(x: 0, y: 10, width: 1, height: 34))
        #expect(tiny.gridViewportFrame.minY == 52)
        #expect(tiny.indicatorFrame(pageCount: 3).minY == -92)
    }

    @Test func negativeAndNonfiniteInputsSanitizeToZeroWithoutPoisoningGeometry() {
        let zero = LaunchpadLayout(size: .zero)
        for value in [CGFloat.nan, .infinity, -.infinity, -1, -.greatestFiniteMagnitude] {
            let layout = LaunchpadLayout(size: CGSize(width: value, height: value),
                                         bottomDockInset: value, leftInset: value, rightInset: value)
            #expect(layout == zero)
            #expect(layout.size == .zero)
            #expect(layout.bottomDockInset == 0)
            #expect(layout.leftInset == 0)
            #expect(layout.rightInset == 0)
            #expect(scalars(layout).allSatisfy { $0.isFinite })
        }
        let mixed = LaunchpadLayout(size: CGSize(width: CGFloat.nan, height: 900), bottomDockInset: .infinity)
        #expect(mixed.size == CGSize(width: 0, height: 900))
        #expect(mixed.scale == 0)
        #expect(scalars(mixed).allSatisfy { $0.isFinite })
    }

    @Test func extremeFiniteInsetsCannotMakeGeometryNonfiniteOrBoundsNegative() {
        for size in [CGSize.zero, CGSize(width: 100, height: 100),
                     CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)] {
            let layout = LaunchpadLayout(size: size, bottomDockInset: .greatestFiniteMagnitude,
                                         leftInset: .greatestFiniteMagnitude, rightInset: .greatestFiniteMagnitude)
            #expect(scalars(layout).allSatisfy { $0.isFinite })
            #expect(layout.leftInset == size.width)
            #expect(layout.rightInset == size.width)
            #expect(layout.gridViewportFrame.width == 0)
            #expect(layout.gridViewportFrame.height == 0)
            #expect(layout.scale == 0)
            #expect(layout.gridWidth == 0)
            #expect(layout.gridHeight == 0)
            #expect(layout.verticalOverflow == 0)
            #expect(layout.horizontalOverflow >= 0)
            #expect(!layout.requiresVerticalScrolling)
            #expect(!layout.requiresHorizontalScrolling)
        }
        #expect(LaunchpadLayout(size: CGSize(width: 100_000, height: 100_000)).scale == 1.65)
        let enormous = LaunchpadLayout(size: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                   height: CGFloat.greatestFiniteMagnitude))
        #expect(enormous.scale == 1.65)
        #expect(scalars(enormous).allSatisfy { $0.isFinite })
    }

    private func slots(_ layout: LaunchpadLayout) -> [CGRect] {
        layout.slots.map { $0.cellFrame.offsetBy(dx: layout.gridFrame.minX, dy: layout.gridFrame.minY) }
    }

    private func close(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.000001
    }

    private func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        inner.minX >= outer.minX - 0.000001 && inner.maxX <= outer.maxX + 0.000001
            && inner.minY >= outer.minY - 0.000001 && inner.maxY <= outer.maxY + 0.000001
    }

    private func scalars(_ layout: LaunchpadLayout) -> [CGFloat] {
        var result = [
            layout.size.width, layout.size.height, layout.bottomDockInset,
            layout.leftInset, layout.rightInset, layout.scale, layout.iconSize,
            layout.labelWidth, layout.labelHeight, layout.iconLabelSpacing, layout.cellVerticalPadding,
            layout.cellWidth, layout.columnSpacing, layout.columnPitch, layout.rowSpacing,
            layout.cellHeight, layout.gridWidth, layout.gridHeight,
            layout.verticalOverflow, layout.horizontalOverflow
        ]
        for frame in [layout.searchFrame, layout.gridFrame, layout.gridViewportFrame,
                      layout.indicatorFrame(pageCount: Int.max)] {
            result += [frame.origin.x, frame.origin.y, frame.width, frame.height, frame.maxX, frame.maxY]
        }
        return result
    }
}
