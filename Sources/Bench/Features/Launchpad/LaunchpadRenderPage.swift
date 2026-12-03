import Foundation

/// Page content is captured before a slide starts. Its identity and item list stay
/// unchanged for the entire transition; committing the logical page happens only
/// after the visual translation finishes.
struct LaunchpadRenderPage: Identifiable, Equatable {
    let index: Int
    let items: [LaunchpadGridItem]
    var apps: [LaunchpadApp] { items.flatMap(\.previewApps) }
    var id: Int { index }

    init(index: Int, apps: [LaunchpadApp]) {
        self.index = index
        self.items = apps.map(LaunchpadGridItem.app)
    }

    init(index: Int, items: [LaunchpadGridItem]) {
        self.index = index
        self.items = items
    }
}
