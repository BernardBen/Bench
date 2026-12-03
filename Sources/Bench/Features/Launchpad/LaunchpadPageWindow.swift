import Foundation

/// The same bounded page window drives rendered cells and icon preparation.
/// Each page has an absolute offset relative to the logical current page, so
/// inserting/removing a neighbor never shifts the remaining page's local origin.
struct LaunchpadPageWindow {
    let page: Int
    let pageCount: Int
    var indices: [Int] {
        Array(max(0, page - 1)...min(pageCount - 1, page + 1))
    }
    var prioritizedIndices: [Int] { [page] + indices.filter { $0 != page } }

    init(page: Int, pageCount: Int) {
        self.pageCount = max(1, pageCount)
        self.page = min(max(page, 0), self.pageCount - 1)
    }

    func offset(for index: Int, width: CGFloat, drag: CGFloat) -> CGFloat {
        guard indices.contains(index), width.isFinite, width > 0, drag.isFinite else { return 0 }
        return CGFloat(index - page) * width + drag
    }
}
