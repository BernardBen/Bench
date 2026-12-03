import Foundation

/// Total history limit. Favorites count toward the limit but are never evicted by it.
enum ClipboardCapacity {
    static let defaultLimit = 50
    static let legacyLimit = 500
    static let presets = [20, 50, 100, 200, 500]
    static let inputRange = 1...5_000

    static func initialLimit(stored: Int?, loadedCount: Int) -> Int {
        if let stored, stored > 0 { return stored }
        // Previously the implicit default was 500. An upgrade is not consent to
        // delete an existing history. Let the user explicitly choose a lower cap.
        return loadedCount > defaultLimit ? max(legacyLimit, loadedCount) : defaultLimit
    }
}

enum ClipboardCapacityChange: Equatable {
    case applied
    case needsConfirmation(removing: Int)
    case failed
}
