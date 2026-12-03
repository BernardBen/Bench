import AppKit

/// A1's approved double-loop silhouette, without the application tile background.
/// Vector template renders at the status bar's actual backing scale.
@MainActor
enum BenchStatusIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        image.lockFocus()
        defer { image.unlockFocus() }
        let p = NSBezierPath()
        p.windingRule = .evenOdd
        p.move(to: NSPoint(x: 282, y: 328))
        p.curve(to: NSPoint(x:742,y:328), controlPoint1:NSPoint(x:364,y:313), controlPoint2:NSPoint(x:660,y:313))
        p.curve(to: NSPoint(x:799,y:408), controlPoint1:NSPoint(x:795,y:338), controlPoint2:NSPoint(x:809,y:370))
        p.curve(to: NSPoint(x:781,y:668), controlPoint1:NSPoint(x:855,y:476), controlPoint2:NSPoint(x:845,y:606))
        p.curve(to: NSPoint(x:512,y:653), controlPoint1:NSPoint(x:709,y:737), controlPoint2:NSPoint(x:581,y:729))
        p.curve(to: NSPoint(x:243,y:668), controlPoint1:NSPoint(x:443,y:729), controlPoint2:NSPoint(x:315,y:737))
        p.curve(to: NSPoint(x:225,y:408), controlPoint1:NSPoint(x:179,y:606), controlPoint2:NSPoint(x:169,y:476))
        p.curve(to: NSPoint(x:282,y:328), controlPoint1:NSPoint(x:215,y:370), controlPoint2:NSPoint(x:229,y:338))
        p.close()
        for x: CGFloat in [298,546] {
            p.appendRoundedRect(NSRect(x:x,y:413,width:180,height:194), xRadius:70, yRadius:70)
        }
        // Fit the complete silhouette into 17 points, centered and vertically flipped.
        let b = p.bounds
        let scale = 17 / b.width
        let transform = AffineTransform(m11:scale,m12:0,m21:0,m22:-scale,
            tX:9 - b.midX*scale,tY:9 + b.midY*scale)
        p.transform(using: transform)
        NSColor.black.setFill(); p.fill()
        image.isTemplate = true
        image.accessibilityDescription = "Bench"
        return image
    }
}
