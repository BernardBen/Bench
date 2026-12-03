import Foundation

extension LaunchpadLayout {
    /// Convert the exact same top-left local indicator rectangle used by the
    /// content layout into AppKit's global bottom-left screen coordinates.
    func indicatorScreenFrame(pageCount: Int, screenOrigin: CGPoint) -> CGRect {
        let local = indicatorFrame(pageCount: pageCount)
        return CGRect(x: screenOrigin.x + local.minX,
                      y: screenOrigin.y + size.height - local.maxY,
                      width: local.width, height: local.height)
    }
}
