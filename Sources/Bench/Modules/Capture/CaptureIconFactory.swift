import AppKit
import CoreGraphics
import Foundation

/// Custom Retina-crisp vector icon factory for Bench's screenshot toolbar & top mode switcher.
/// All icons obey a unified 24×24 grid with 1.75pt round-cap/round-join strokes so every tool
/// shares identical optical weight and proportions.
enum CaptureIconKind {
    // Top mode switcher
    case modeCapture
    case modeLongShot  // L3: 滚动视窗
    case modeRecord    // 同心红点

    // Annotation tools
    case rectangle
    case line
    case spotlight
    case ellipse
    case arrow
    case pen           // 带笔迹铅笔
    case highlighter
    case stepBadge     // 圆圈 ①
    case text          // 极简大写 T
    case tag           // 飞书式标签
    case mosaic        // 2×2 棋盘点
    case blur          // 极简水滴

    // Smart actions
    case privacy       // 极简盾牌
    case ocr           // 取景框三线
    case translate     // T1: 极简「译」字感
    case pin           // 直立大头针

    // History & output
    case undo          // 标准弯钩箭
    case redo          // 镜像弯钩箭
    case save          // 托盘下载箭
    case cancel        // 小巧叉号
    case checkmark     // 加粗对勾
}

enum CaptureIconFactory {
    static func image(
        _ kind: CaptureIconKind,
        pointSize: CGFloat = 17,
        tint: NSColor = .white
    ) -> NSImage {
        let img = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            let scale = rect.width / 24.0
            ctx.scaleBy(x: scale, y: scale)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(1.75)
            ctx.setStrokeColor(tint.cgColor)
            ctx.setFillColor(tint.cgColor)

            draw(kind, in: ctx, tint: tint)

            ctx.restoreGState()
            return true
        }
        img.isTemplate = false
        return img
    }

    private static func draw(_ kind: CaptureIconKind, in ctx: CGContext, tint: NSColor) {
        switch kind {
        case .modeCapture:
            strokeViewfinder(in: ctx)

        case .modeLongShot:
            // L3: 滚动视窗 (rounded viewport frame + right vertical scroll track & thumb)
            addRoundedRect(CGRect(x: 5, y: 4.5, width: 11, height: 15), radius: 2, in: ctx)
            ctx.strokePath()
            ctx.setStrokeColor(tint.withAlphaComponent(0.42).cgColor)
            ctx.move(to: CGPoint(x: 19, y: 6.5))
            ctx.addLine(to: CGPoint(x: 19, y: 17.5))
            ctx.strokePath()
            ctx.setStrokeColor(tint.cgColor)
            ctx.setLineWidth(2.1)
            ctx.move(to: CGPoint(x: 19, y: 9))
            ctx.addLine(to: CGPoint(x: 19, y: 13))
            ctx.strokePath()

        case .modeRecord:
            // 同心录制红点
            ctx.addEllipse(in: CGRect(x: 4.5, y: 4.5, width: 15, height: 15))
            ctx.strokePath()
            ctx.setFillColor(NSColor(hex: 0xEF4444).cgColor)
            ctx.fillEllipse(in: CGRect(x: 8.4, y: 8.4, width: 7.2, height: 7.2))

        case .rectangle:
            addRoundedRect(CGRect(x: 4, y: 5.5, width: 16, height: 13), radius: 2, in: ctx)
            ctx.strokePath()

        case .line:
            ctx.move(to: CGPoint(x: 5.5, y: 18.5))
            ctx.addLine(to: CGPoint(x: 18.5, y: 5.5))
            ctx.strokePath()

        case .spotlight:
            // Outer muted frame + bright inner focus window
            ctx.saveGState()
            ctx.setStrokeColor(tint.withAlphaComponent(0.45).cgColor)
            addRoundedRect(CGRect(x: 3.8, y: 4.8, width: 16.4, height: 14.4), radius: 2.5, in: ctx)
            ctx.strokePath()
            ctx.restoreGState()
            addRoundedRect(CGRect(x: 7.4, y: 8.2, width: 9.2, height: 7.6), radius: 1.6, in: ctx)
            ctx.strokePath()

        case .ellipse:
            ctx.addEllipse(in: CGRect(x: 4.5, y: 4.5, width: 15, height: 15))
            ctx.strokePath()

        case .arrow:
            ctx.move(to: CGPoint(x: 6, y: 18))
            ctx.addLine(to: CGPoint(x: 18, y: 6))
            ctx.move(to: CGPoint(x: 10.5, y: 6))
            ctx.addLine(to: CGPoint(x: 18, y: 6))
            ctx.addLine(to: CGPoint(x: 18, y: 13.5))
            ctx.strokePath()

        case .pen:
            // 带曲线笔迹铅笔（参照飞书）
            ctx.move(to: CGPoint(x: 15.5, y: 4.5))
            ctx.addLine(to: CGPoint(x: 18.5, y: 7.5))
            ctx.addLine(to: CGPoint(x: 9, y: 17))
            ctx.addLine(to: CGPoint(x: 6, y: 17))
            ctx.addLine(to: CGPoint(x: 6, y: 14))
            ctx.closePath()
            ctx.move(to: CGPoint(x: 4.5, y: 19.6))
            ctx.addCurve(
                to: CGPoint(x: 19.5, y: 19.6),
                control1: CGPoint(x: 8.5, y: 17.6),
                control2: CGPoint(x: 15.5, y: 21.6)
            )
            ctx.strokePath()

        case .highlighter:
            ctx.move(to: CGPoint(x: 14.5, y: 4.5))
            ctx.addLine(to: CGPoint(x: 19.5, y: 9.5))
            ctx.addLine(to: CGPoint(x: 11.5, y: 17.5))
            ctx.addLine(to: CGPoint(x: 6.5, y: 17.5))
            ctx.addLine(to: CGPoint(x: 6.5, y: 12.5))
            ctx.closePath()
            ctx.move(to: CGPoint(x: 5, y: 19.5))
            ctx.addLine(to: CGPoint(x: 19, y: 19.5))
            ctx.strokePath()

        case .stepBadge:
            // 圆圈 ①
            ctx.addEllipse(in: CGRect(x: 4.5, y: 4.5, width: 15, height: 15))
            ctx.move(to: CGPoint(x: 10.8, y: 9.8))
            ctx.addLine(to: CGPoint(x: 12.3, y: 8.5))
            ctx.addLine(to: CGPoint(x: 12.3, y: 15.5))
            ctx.move(to: CGPoint(x: 10.7, y: 15.5))
            ctx.addLine(to: CGPoint(x: 13.7, y: 15.5))
            ctx.strokePath()

        case .text:
            // 极简大写 T
            ctx.move(to: CGPoint(x: 5.5, y: 6.5))
            ctx.addLine(to: CGPoint(x: 18.5, y: 6.5))
            ctx.move(to: CGPoint(x: 12, y: 6.5))
            ctx.addLine(to: CGPoint(x: 12, y: 18))
            ctx.move(to: CGPoint(x: 9.2, y: 18))
            ctx.addLine(to: CGPoint(x: 14.8, y: 18))
            ctx.strokePath()

        case .tag:
            // 飞书式标签（带左侧指向尖角的胶囊标签）
            ctx.move(to: CGPoint(x: 4.5, y: 12))
            ctx.addLine(to: CGPoint(x: 9.2, y: 6.8))
            ctx.addLine(to: CGPoint(x: 18.2, y: 6.8))
            ctx.addArc(tangent1End: CGPoint(x: 19.8, y: 6.8), tangent2End: CGPoint(x: 19.8, y: 8.4), radius: 1.6)
            ctx.addLine(to: CGPoint(x: 19.8, y: 15.6))
            ctx.addArc(tangent1End: CGPoint(x: 19.8, y: 17.2), tangent2End: CGPoint(x: 18.2, y: 17.2), radius: 1.6)
            ctx.addLine(to: CGPoint(x: 9.2, y: 17.2))
            ctx.closePath()
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: 8.6, y: 10.9, width: 2.2, height: 2.2))

        case .mosaic:
            // 2×2 棋盘点
            addRoundedRect(CGRect(x: 5, y: 5, width: 5.5, height: 5.5), radius: 1, in: ctx)
            addRoundedRect(CGRect(x: 13.5, y: 13.5, width: 5.5, height: 5.5), radius: 1, in: ctx)
            ctx.strokePath()
            addRoundedRect(CGRect(x: 13.5, y: 5, width: 5.5, height: 5.5), radius: 1, in: ctx)
            addRoundedRect(CGRect(x: 5, y: 13.5, width: 5.5, height: 5.5), radius: 1, in: ctx)
            ctx.fillPath()

        case .blur:
            // 极简水滴
            ctx.move(to: CGPoint(x: 12, y: 4.5))
            ctx.addCurve(to: CGPoint(x: 17.5, y: 14.3), control1: CGPoint(x: 14.8, y: 7.5), control2: CGPoint(x: 17.5, y: 11.2))
            ctx.addArc(center: CGPoint(x: 12, y: 14.3), radius: 5.5, startAngle: 0, endAngle: .pi, clockwise: false)
            ctx.addCurve(to: CGPoint(x: 12, y: 4.5), control1: CGPoint(x: 6.5, y: 11.2), control2: CGPoint(x: 9.2, y: 7.5))
            ctx.strokePath()

        case .privacy:
            // 极简盾牌 + 横杠
            ctx.move(to: CGPoint(x: 12, y: 4))
            ctx.addLine(to: CGPoint(x: 18.5, y: 6.6))
            ctx.addLine(to: CGPoint(x: 18.5, y: 11.6))
            ctx.addCurve(to: CGPoint(x: 12, y: 19.8), control1: CGPoint(x: 18.5, y: 15.8), control2: CGPoint(x: 15.8, y: 18.4))
            ctx.addCurve(to: CGPoint(x: 5.5, y: 11.6), control1: CGPoint(x: 8.2, y: 18.4), control2: CGPoint(x: 5.5, y: 15.8))
            ctx.addLine(to: CGPoint(x: 5.5, y: 6.6))
            ctx.closePath()
            ctx.move(to: CGPoint(x: 9, y: 12))
            ctx.addLine(to: CGPoint(x: 15, y: 12))
            ctx.strokePath()

        case .ocr:
            // 取景框三线
            strokeViewfinder(in: ctx)
            ctx.move(to: CGPoint(x: 8.5, y: 9.5))
            ctx.addLine(to: CGPoint(x: 15.5, y: 9.5))
            ctx.move(to: CGPoint(x: 8.5, y: 12))
            ctx.addLine(to: CGPoint(x: 15.5, y: 12))
            ctx.move(to: CGPoint(x: 8.5, y: 14.5))
            ctx.addLine(to: CGPoint(x: 13, y: 14.5))
            ctx.strokePath()

        case .translate:
            // T1: 极简「译」字感
            ctx.move(to: CGPoint(x: 5, y: 7))
            ctx.addLine(to: CGPoint(x: 13, y: 7))
            ctx.move(to: CGPoint(x: 9, y: 4.8))
            ctx.addLine(to: CGPoint(x: 9, y: 7))
            ctx.addQuadCurve(to: CGPoint(x: 5, y: 14.2), control: CGPoint(x: 8.6, y: 11.4))
            ctx.move(to: CGPoint(x: 7.2, y: 10.5))
            ctx.addQuadCurve(to: CGPoint(x: 11.8, y: 14), control: CGPoint(x: 9.2, y: 12.6))
            ctx.move(to: CGPoint(x: 14, y: 19))
            ctx.addLine(to: CGPoint(x: 16.8, y: 12))
            ctx.addLine(to: CGPoint(x: 19.6, y: 19))
            ctx.move(to: CGPoint(x: 15, y: 16.8))
            ctx.addLine(to: CGPoint(x: 18.6, y: 16.8))
            ctx.strokePath()

        case .pin:
            // 直立大头针
            ctx.move(to: CGPoint(x: 8.8, y: 5))
            ctx.addLine(to: CGPoint(x: 15.2, y: 5))
            ctx.addLine(to: CGPoint(x: 14.2, y: 9.8))
            ctx.addLine(to: CGPoint(x: 16.4, y: 12.4))
            ctx.addLine(to: CGPoint(x: 7.6, y: 12.4))
            ctx.addLine(to: CGPoint(x: 9.8, y: 9.8))
            ctx.closePath()
            ctx.move(to: CGPoint(x: 12, y: 12.4))
            ctx.addLine(to: CGPoint(x: 12, y: 19.2))
            ctx.strokePath()

        case .undo:
            drawUndoPath(in: ctx)

        case .redo:
            ctx.translateBy(x: 24, y: 0)
            ctx.scaleBy(x: -1, y: 1)
            drawUndoPath(in: ctx)

        case .save:
            // 托盘下载箭
            ctx.move(to: CGPoint(x: 12, y: 5))
            ctx.addLine(to: CGPoint(x: 12, y: 14.8))
            ctx.move(to: CGPoint(x: 8.5, y: 11.5))
            ctx.addLine(to: CGPoint(x: 12, y: 15))
            ctx.addLine(to: CGPoint(x: 15.5, y: 11.5))
            ctx.move(to: CGPoint(x: 5.2, y: 16.5))
            ctx.addLine(to: CGPoint(x: 5.2, y: 18.1))
            ctx.addArc(tangent1End: CGPoint(x: 5.2, y: 19.5), tangent2End: CGPoint(x: 6.6, y: 19.5), radius: 1.4)
            ctx.addLine(to: CGPoint(x: 17.4, y: 19.5))
            ctx.addArc(tangent1End: CGPoint(x: 18.8, y: 19.5), tangent2End: CGPoint(x: 18.8, y: 18.1), radius: 1.4)
            ctx.addLine(to: CGPoint(x: 18.8, y: 16.5))
            ctx.strokePath()

        case .cancel:
            // 小巧叉号
            ctx.setLineWidth(1.9)
            ctx.move(to: CGPoint(x: 8.2, y: 8.2))
            ctx.addLine(to: CGPoint(x: 15.8, y: 15.8))
            ctx.move(to: CGPoint(x: 15.8, y: 8.2))
            ctx.addLine(to: CGPoint(x: 8.2, y: 15.8))
            ctx.strokePath()

        case .checkmark:
            ctx.setLineWidth(2.2)
            ctx.move(to: CGPoint(x: 5.5, y: 12.5))
            ctx.addLine(to: CGPoint(x: 9.7, y: 16.7))
            ctx.addLine(to: CGPoint(x: 18.5, y: 7.5))
            ctx.strokePath()
        }
    }

    private static func strokeViewfinder(in ctx: CGContext) {
        // Top-left
        ctx.move(to: CGPoint(x: 4.8, y: 8.5))
        ctx.addLine(to: CGPoint(x: 4.8, y: 6.3))
        ctx.addArc(tangent1End: CGPoint(x: 4.8, y: 4.8), tangent2End: CGPoint(x: 6.3, y: 4.8), radius: 1.5)
        ctx.addLine(to: CGPoint(x: 8.5, y: 4.8))
        // Top-right
        ctx.move(to: CGPoint(x: 15.5, y: 4.8))
        ctx.addLine(to: CGPoint(x: 17.7, y: 4.8))
        ctx.addArc(tangent1End: CGPoint(x: 19.2, y: 4.8), tangent2End: CGPoint(x: 19.2, y: 6.3), radius: 1.5)
        ctx.addLine(to: CGPoint(x: 19.2, y: 8.5))
        // Bottom-right
        ctx.move(to: CGPoint(x: 19.2, y: 15.5))
        ctx.addLine(to: CGPoint(x: 19.2, y: 17.7))
        ctx.addArc(tangent1End: CGPoint(x: 19.2, y: 19.2), tangent2End: CGPoint(x: 17.7, y: 19.2), radius: 1.5)
        ctx.addLine(to: CGPoint(x: 15.5, y: 19.2))
        // Bottom-left
        ctx.move(to: CGPoint(x: 8.5, y: 19.2))
        ctx.addLine(to: CGPoint(x: 6.3, y: 19.2))
        ctx.addArc(tangent1End: CGPoint(x: 4.8, y: 19.2), tangent2End: CGPoint(x: 4.8, y: 17.7), radius: 1.5)
        ctx.addLine(to: CGPoint(x: 4.8, y: 15.5))
        ctx.strokePath()
    }

    private static func drawUndoPath(in ctx: CGContext) {
        ctx.move(to: CGPoint(x: 8.8, y: 8))
        ctx.addLine(to: CGPoint(x: 5, y: 11.8))
        ctx.addLine(to: CGPoint(x: 8.8, y: 15.6))
        ctx.move(to: CGPoint(x: 5.5, y: 11.8))
        ctx.addLine(to: CGPoint(x: 14, y: 11.8))
        ctx.addArc(center: CGPoint(x: 14, y: 15.8), radius: 4, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        ctx.addLine(to: CGPoint(x: 12, y: 19.8))
        ctx.strokePath()
    }

    private static func addRoundedRect(_ rect: CGRect, radius: CGFloat, in ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
    }
}
