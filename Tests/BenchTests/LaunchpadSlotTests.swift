import Foundation
import Testing
@testable import Bench

struct LaunchpadSlotTests {
    @Test func allPagesReuseTheSameThirtyFiveSlotPositionsRegardlessOfTitles() {
        let short = (0..<35).map { "应用\($0)" }
        let long = (0..<35).map { "A very long application title \($0) with several words that previously wrapped" }
        let mixed = (0..<35).map { $0.isMultiple(of: 2) ? "短" : "DB Browser for SQLite\n\t多语言名称\($0)" }
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440)] {
            let layout = LaunchpadLayout(size: size)
            let baseline = layout.slots
            for names in [short, long, mixed, Array(mixed.prefix(3)), []] {
                let occupied = baseline.filter { $0.index < names.count }
                #expect(occupied == Array(baseline.prefix(names.count)))
                #expect(layout.slots.count == 35)
                #expect(layout.slots == baseline)
                for slot in occupied {
                    #expect(slot.cellFrame.contains(slot.iconFrameInGrid))
                    #expect(slot.cellFrame.contains(slot.labelFrameInGrid))
                    #expect(slot.labelFrame.height == layout.labelHeight)
                }
            }
        }
    }

    @Test func slotRowAndColumnAreOnlyFunctionsOfIndex() {
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        for slot in layout.slots {
            #expect(slot.index == slot.id)
            #expect(slot.cellFrame.minX == CGFloat(slot.index % 7) * 168)
            #expect(slot.cellFrame.minY == CGFloat(slot.index / 7) * 148)
        }
        #expect(layout.slots[34].cellFrame.maxY == layout.gridHeight)
        #expect(layout.slots[34].cellFrame.maxX == layout.gridWidth)
    }

    @Test func screenshotFirstPageReferenceKeepsTopAndBottomBreathingRoom() {
        // The user's full-screen first page normalizes to ~114.5,262.5,...706.5
        // icon centers at a 1440x900 logical viewport; no second-line text involved.
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        let centers = [0, 7, 14, 21, 28].map { layout.slots[$0].iconFrameInGrid.midY + layout.gridFrame.minY }
        #expect(centers == [114.5, 262.5, 410.5, 558.5, 706.5])
        #expect(layout.searchFrame == CGRect(x: 590, y: 10, width: 260, height: 34))
        #expect(layout.indicatorFrame(pageCount: 3) == CGRect(x: 696, y: 807, width: 48, height: 18))
        let lastLabelBottom = layout.gridFrame.minY + layout.slots[28].labelFrameInGrid.maxY
        #expect(layout.indicatorFrame(pageCount: 3).minY - lastLabelBottom == 26.5)
    }

    @Test func titlesNeverIntroduceAnotherLineOrPerTitleFontScaling() {
        #expect(LaunchpadTitlePolicy.lineLimit == 1)
        #expect(LaunchpadTitlePolicy.displayText("DB Browser\nfor\tSQLite") == "DB Browser for SQLite")
        #expect(LaunchpadTitlePolicy.displayText("  总部 | Universe\r\nFederation  ") == "总部 | Universe Federation")
        #expect(LaunchpadTitlePolicy.displayText("备忘录") == "备忘录")
        #expect(LaunchpadTitlePolicy.displayText("") == "")
        let long = String(repeating: "LongTitle", count: 40)
        #expect(LaunchpadTitlePolicy.displayText(long) == long) // Visual tail truncation, not data loss.
        let layout = LaunchpadLayout(size: CGSize(width: 1440, height: 900))
        #expect(layout.labelHeight == 17)
        #expect(layout.labelFontSize == 13.5)
    }
}
