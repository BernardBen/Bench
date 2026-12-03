import Foundation

/// Visual state is independent from the model's committed page. Stable page IDs
/// and app snapshots are captured before a slide; only one deck translation is
/// animated. There is no page-data mutation until that slide finishes.
struct LaunchpadDeckState {
    var anchorPage: Int = 0
    var pages: [LaunchpadRenderPage] = []
    var translation: CGFloat = 0

    func offset(for index: Int, width: CGFloat) -> CGFloat {
        CGFloat(index - anchorPage) * width + translation
    }
}
