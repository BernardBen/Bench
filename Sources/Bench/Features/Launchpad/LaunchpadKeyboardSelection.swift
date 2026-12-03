/// Value-only keyboard selection. The caller resets on query/presentation changes
/// and uses the returned global index to reveal a page or open an application.
struct LaunchpadKeyboardSelection {
    enum Outcome: Equatable {
        case passThrough
        case select(index: Int)
        case open(index: Int)
    }

    private(set) var selectedID: String? = nil

    mutating func reset() {
        selectedID = nil
    }

    /// Preserve identity across catalog reordering, but never retain a removed app.
    mutating func reconcile(apps: [LaunchpadApp]) {
        guard let selectedID else { return }
        if !apps.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }

    mutating func handle(
        keyCode: UInt16,
        apps: [LaunchpadApp],
        page: Int,
        pageSize: Int = 35,
        columns: Int = 7,
        hasMarkedText: Bool = false,
        hasEditingModifiers: Bool = false
    ) -> Outcome {
        // Native editing, IME composition and unrelated keys must not mutate even
        // a stale selection. The caller owns query-change and Escape handling.
        guard !hasMarkedText, !hasEditingModifiers,
              let key = Key(rawValue: keyCode) else { return .passThrough }

        reconcile(apps: apps)
        guard !apps.isEmpty else { return .passThrough }

        let target: Int
        if let selectedID, let index = apps.firstIndex(where: { $0.id == selectedID }) {
            let lastIndex = apps.count - 1
            let rowStep = max(1, columns)
            switch key {
            case .left:
                target = index - min(index, 1)
            case .right:
                target = index + min(lastIndex - index, 1)
            case .up:
                target = index - min(index, rowStep)
            case .down:
                // Clamp the step before addition: a huge column count cannot
                // overflow, and an incomplete final row lands on its last app.
                target = index + min(lastIndex - index, rowStep)
            case .returnKey, .keypadEnter:
                target = index
            }
        } else {
            switch key {
            case .left, .right:
                return .passThrough // Keep native search-field caret movement.
            case .up, .down, .returnKey, .keypadEnter:
                let size = max(1, pageSize)
                let lastPage = (apps.count - 1) / size
                let clampedPage = min(max(0, page), lastPage)
                // Clamp before multiplication so the product is <= count - 1.
                target = clampedPage * size
            }
        }

        selectedID = apps[target].id
        switch key {
        case .returnKey, .keypadEnter:
            return .open(index: target)
        case .left, .right, .up, .down:
            return .select(index: target)
        }
    }

    /// Physical Carbon key codes, without importing AppKit or Carbon.
    private enum Key: UInt16 {
        case left = 123
        case right = 124
        case down = 125
        case up = 126
        case returnKey = 36
        case keypadEnter = 76
    }
}
