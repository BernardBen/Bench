import Foundation

/// Only adjacent page transitions have both source and destination in the bounded
/// page±1 working set. Distant dot jumps replace immediately instead of showing
/// empty intermediate pages while the destination icons are being prepared.
enum LaunchpadPageTransition {
    static func slides(from source: Int, to destination: Int) -> Bool {
        guard source >= 0, destination >= 0, source != destination else { return false }
        return max(source, destination) - min(source, destination) == 1
    }
}
