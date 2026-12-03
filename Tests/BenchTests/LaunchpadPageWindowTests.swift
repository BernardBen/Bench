import Foundation
import Testing
@testable import Bench

struct LaunchpadPageWindowTests {
    @Test func renderedPagesNeverExceedThreeAndCacheUsesSameWindow() {
        for count in [1, 2, 3, 4, 100] {
            for page in 0..<count {
                let window = LaunchpadPageWindow(page: page, pageCount: count)
                #expect(window.indices.count <= 3)
                #expect(window.indices.contains(page))
                #expect(Set(window.indices) == Set(window.prioritizedIndices))
                #expect(window.prioritizedIndices.first == page)
            }
        }
    }

    @Test func neighboringPositionsAreAbsoluteAndStableAcrossShifts() {
        let current = LaunchpadPageWindow(page: 2, pageCount: 5)
        #expect(current.offset(for: 1, width: 1440, drag: -20) == -1460)
        #expect(current.offset(for: 2, width: 1440, drag: -20) == -20)
        #expect(current.offset(for: 3, width: 1440, drag: -20) == 1420)
        let next = LaunchpadPageWindow(page: 3, pageCount: 5)
        #expect(next.offset(for: 2, width: 1440, drag: 0) == -1440)
        #expect(next.offset(for: 3, width: 1440, drag: 0) == 0)
    }

    @Test func emptySearchAndRemovedLastPageClampWithoutInvalidRanges() {
        #expect(LaunchpadPageWindow(page: 2, pageCount: 0).indices == [0])
        #expect(LaunchpadPageWindow(page: -5, pageCount: 5).indices == [0, 1])
        #expect(LaunchpadPageWindow(page: Int.max, pageCount: 3).indices == [1, 2])
    }
}

struct LaunchpadSafeAreaTests {
    @Test func dockInsetsAndIndicatorCoordinatesUseSameLayout() {
        let screen = CGRect(x: -1920, y: 400, width: 1920, height: 1080)
        let visible = CGRect(x: -1880, y: 500, width: 1880, height: 950)
        let safe = LaunchpadSafeArea(screen: screen, visible: visible)
        #expect(safe.bottom == 100)
        #expect(safe.left == 40)
        #expect(safe.right == 0)
        let layout = LaunchpadLayout(size: screen.size, bottomDockInset: safe.bottom,
                                     leftInset: safe.left, rightInset: safe.right)
        let local = layout.indicatorFrame(pageCount: 4)
        let global = layout.indicatorScreenFrame(pageCount: 4, screenOrigin: screen.origin)
        #expect(global.midX == screen.midX)
        #expect(global.minY == visible.minY + 12)
        #expect(global.maxY == screen.maxY - local.minY)
    }
}
