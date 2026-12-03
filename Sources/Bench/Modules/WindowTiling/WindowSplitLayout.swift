import Foundation
import CoreGraphics

enum WindowSplitPreset: String, CaseIterable, Identifiable, Codable {
    case leftRight
    case leftMainRightSide
    case threeColumns
    case mainAndStack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftRight: return "左右分屏"
        case .leftMainRightSide: return "左右主次"
        case .threeColumns: return "三列分屏"
        case .mainAndStack: return "主次三分屏"
        }
    }

    var slotLabels: [String] {
        switch self {
        case .leftRight: return ["左侧", "右侧"]
        case .leftMainRightSide: return ["左主屏", "右辅屏"]
        case .threeColumns: return ["左侧", "中间", "右侧"]
        case .mainAndStack: return ["左主屏", "右上", "右下"]
        }
    }

    var slotCount: Int { slotLabels.count }

    static func fromRoute(_ raw: String) -> WindowSplitPreset? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = WindowSplitPreset(rawValue: trimmed) {
            return direct
        }
        switch trimmed.lowercased() {
        case "lr", "left-right", "leftright": return .leftRight
        case "lr-main", "main-side", "65-35", "leftmainrightside": return .leftMainRightSide
        case "3col", "three", "threecolumns": return .threeColumns
        case "main", "stack", "mainandstack": return .mainAndStack
        default: return nil
        }
    }
}

enum WindowSplitLayout {
    private static func resolvedGap(in rawWorkArea: CGRect, gap: CGFloat) -> CGFloat {
        Foundation.round(max(0, min(gap, min(rawWorkArea.width, rawWorkArea.height) * 0.1)))
    }

    static func fullWorkAreaAXRect(
        in screen: WindowTilingScreen,
        primaryScreenHeight: CGFloat,
        gap: CGFloat
    ) -> CGRect {
        let rawWorkArea = WindowTilingLayout.axRect(fromAppKit: screen.visibleFrame, primaryScreenHeight: primaryScreenHeight)
        let g = resolvedGap(in: rawWorkArea, gap: gap)
        return CGRect(
            x: Foundation.round(rawWorkArea.minX + g),
            y: Foundation.round(rawWorkArea.minY + g),
            width: max(240, Foundation.round(rawWorkArea.width - 2 * g)),
            height: max(240, Foundation.round(rawWorkArea.height - 2 * g))
        )
    }

    static func slotAXRects(
        for preset: WindowSplitPreset,
        in screen: WindowTilingScreen,
        primaryScreenHeight: CGFloat,
        gap: CGFloat
    ) -> [CGRect] {
        let rawWorkArea = WindowTilingLayout.axRect(fromAppKit: screen.visibleFrame, primaryScreenHeight: primaryScreenHeight)
        let g = resolvedGap(in: rawWorkArea, gap: gap)
        let area = fullWorkAreaAXRect(in: screen, primaryScreenHeight: primaryScreenHeight, gap: gap)

        switch preset {
        case .leftRight:
            let w0 = floor((area.width - g) / 2)
            let w1 = area.width - g - w0
            return [
                CGRect(x: area.minX, y: area.minY, width: w0, height: area.height),
                CGRect(x: area.minX + w0 + g, y: area.minY, width: w1, height: area.height)
            ]

        case .leftMainRightSide:
            let w0 = Foundation.round((area.width - g) * 0.65)
            let w1 = area.width - g - w0
            return [
                CGRect(x: area.minX, y: area.minY, width: w0, height: area.height),
                CGRect(x: area.minX + w0 + g, y: area.minY, width: w1, height: area.height)
            ]

        case .threeColumns:
            let usable = area.width - 2 * g
            let w0 = floor(usable / 3)
            let w1 = floor((usable - w0) / 2)
            let w2 = usable - w0 - w1
            let x0 = area.minX
            let x1 = x0 + w0 + g
            let x2 = x1 + w1 + g
            return [
                CGRect(x: x0, y: area.minY, width: w0, height: area.height),
                CGRect(x: x1, y: area.minY, width: w1, height: area.height),
                CGRect(x: x2, y: area.minY, width: w2, height: area.height)
            ]

        case .mainAndStack:
            let wLeft = floor((area.width - g) / 2)
            let wRight = area.width - g - wLeft
            let hTop = floor((area.height - g) / 2)
            let hBottom = area.height - g - hTop
            let xRight = area.minX + wLeft + g
            return [
                CGRect(x: area.minX, y: area.minY, width: wLeft, height: area.height),
                CGRect(x: xRight, y: area.minY, width: wRight, height: hTop),
                CGRect(x: xRight, y: area.minY + hTop + g, width: wRight, height: hBottom)
            ]
        }
    }
}

struct WindowSplitPickerSession<WindowID: Hashable> {
    private(set) var preset: WindowSplitPreset
    private(set) var slots: [WindowID?]
    private(set) var activeSlotIndex: Int

    init(preset: WindowSplitPreset) {
        self.preset = preset
        self.slots = Array(repeating: nil, count: preset.slotCount)
        self.activeSlotIndex = 0
    }

    var isComplete: Bool {
        slots.allSatisfy { $0 != nil }
    }

    var filledCount: Int {
        slots.compactMap { $0 }.count
    }

    func slotIndex(for id: WindowID) -> Int? {
        slots.firstIndex(where: { $0 == id })
    }

    mutating func selectSlot(_ index: Int) {
        guard (0..<slots.count).contains(index) else { return }
        activeSlotIndex = index
    }

    mutating func clearSlot(_ index: Int) {
        guard (0..<slots.count).contains(index) else { return }
        slots[index] = nil
        activeSlotIndex = index
    }

    mutating func switchPreset(_ newPreset: WindowSplitPreset) {
        let kept = slots.compactMap { $0 }
        preset = newPreset
        var nextSlots: [WindowID?] = Array(repeating: nil, count: newPreset.slotCount)
        for (idx, item) in kept.prefix(newPreset.slotCount).enumerated() {
            nextSlots[idx] = item
        }
        slots = nextSlots
        activeSlotIndex = nextSlots.firstIndex(where: { $0 == nil }) ?? 0
    }

    /// Toggles selection for a window. Returns `true` when every slot in the preset is now filled.
    @discardableResult
    mutating func toggleAssign(_ id: WindowID) -> Bool {
        if let existing = slotIndex(for: id) {
            slots[existing] = nil
            activeSlotIndex = existing
            return false
        }

        let target = (0..<slots.count).contains(activeSlotIndex) ? activeSlotIndex : 0
        slots[target] = id

        if let nextEmptyAfter = ((target + 1)..<slots.count).first(where: { slots[$0] == nil }) {
            activeSlotIndex = nextEmptyAfter
        } else if let firstEmpty = slots.firstIndex(where: { $0 == nil }) {
            activeSlotIndex = firstEmpty
        } else {
            activeSlotIndex = target
        }

        return isComplete
    }
}

struct WindowSplitGroupMember<WindowID: Hashable>: Equatable {
    let id: WindowID
    let appName: String
    let windowTitle: String
    let originalAXRect: CGRect
}

enum WindowSplitRemovalPlan<WindowID: Hashable>: Equatable {
    case ignore
    case downgradeToLeftRight(
        remaining: [WindowSplitGroupMember<WindowID>],
        restoredRemoved: [WindowSplitGroupMember<WindowID>]
    )
    case exitRestoreRemaining(
        remaining: WindowSplitGroupMember<WindowID>,
        restoredRemoved: [WindowSplitGroupMember<WindowID>]
    )
    case exitEmpty(restoredRemoved: [WindowSplitGroupMember<WindowID>])
}

struct WindowSplitGroupState<WindowID: Hashable> {
    private(set) var preset: WindowSplitPreset?
    private(set) var activeMembers: [WindowSplitGroupMember<WindowID>] = []
    private(set) var restoreArchive: [WindowID: WindowSplitGroupMember<WindowID>] = [:]
    private(set) var restoreOrder: [WindowID] = []
    private(set) var isActive: Bool = false

    var restorableCount: Int { restoreOrder.count }

    mutating func recordApplied(preset: WindowSplitPreset, members: [WindowSplitGroupMember<WindowID>]) {
        var resolvedMembers: [WindowSplitGroupMember<WindowID>] = []
        var nextArchive: [WindowID: WindowSplitGroupMember<WindowID>] = [:]
        var nextOrder: [WindowID] = []
        var seen = Set<WindowID>()

        for member in members {
            guard seen.insert(member.id).inserted else { continue }
            let originalRect = restoreArchive[member.id]?.originalAXRect ?? member.originalAXRect
            let preserved = WindowSplitGroupMember(
                id: member.id,
                appName: member.appName,
                windowTitle: member.windowTitle,
                originalAXRect: originalRect
            )
            resolvedMembers.append(preserved)
            nextArchive[member.id] = preserved
            nextOrder.append(member.id)
        }

        self.preset = resolvedMembers.isEmpty ? nil : preset
        self.activeMembers = resolvedMembers
        self.restoreArchive = nextArchive
        self.restoreOrder = nextOrder
        self.isActive = resolvedMembers.count >= 2
    }

    mutating func handleMembersRemoved(
        _ removedIDs: Set<WindowID>,
        explicitRemoval: Bool
    ) -> WindowSplitRemovalPlan<WindowID> {
        guard isActive else { return .ignore }

        let matchedRemoved = activeMembers.filter { removedIDs.contains($0.id) }
        guard !matchedRemoved.isEmpty else { return .ignore }

        let remaining = activeMembers.filter { !removedIDs.contains($0.id) }
        let restoredRemoved = explicitRemoval ? matchedRemoved : []

        let matchedIDSet = Set(matchedRemoved.map(\.id))
        for id in matchedIDSet {
            restoreArchive.removeValue(forKey: id)
        }
        restoreOrder.removeAll { matchedIDSet.contains($0) }

        if remaining.count >= 2 {
            if remaining.count == 2 {
                preset = .leftRight
                activeMembers = remaining
                isActive = true
                return .downgradeToLeftRight(remaining: remaining, restoredRemoved: restoredRemoved)
            }
            activeMembers = remaining
            return .ignore
        }

        if remaining.count == 1 {
            isActive = false
            activeMembers = []
            restoreArchive.removeAll()
            restoreOrder.removeAll()
            preset = nil
            return .exitRestoreRemaining(remaining: remaining[0], restoredRemoved: restoredRemoved)
        }

        isActive = false
        activeMembers = []
        restoreArchive.removeAll()
        restoreOrder.removeAll()
        preset = nil
        return .exitEmpty(restoredRemoved: restoredRemoved)
    }

    mutating func popRestoreAll() -> [WindowSplitGroupMember<WindowID>] {
        let collected = restoreOrder.compactMap { restoreArchive[$0] }
        isActive = false
        activeMembers = []
        restoreArchive.removeAll()
        restoreOrder.removeAll()
        preset = nil
        return collected
    }
}
