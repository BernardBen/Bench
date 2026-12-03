import Foundation

struct LaunchpadIndicatorMetrics {
    let pageCount: Int
    var width: CGFloat { CGFloat(pageCount) * 6 + CGFloat(pageCount - 1) * 7 + 16 }
    let height: CGFloat = 18

    init(pageCount: Int) { self.pageCount = max(1, pageCount) }

    func frame(in screen: CGRect) -> CGRect {
        CGRect(x: screen.midX - width / 2, y: screen.minY + 75, width: width, height: height)
    }
}
