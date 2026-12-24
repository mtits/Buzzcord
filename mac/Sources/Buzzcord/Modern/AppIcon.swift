import AppKit

// The Dock and menu bar icon follow the layout and the theme, drawn as Windows draws its window
// and tray icons (AppBitmap in src/Icons.cs). The icon in the app's own bundle is always the
// classic light one.
@MainActor
enum AppIcon {
    static func current(_ size: CGFloat) -> NSImage {
        image(size, modern: (NSApp.delegate as? AppDelegate)?.modern != nil, dark: ModernWindowController.dark)
    }

    // Classic: the purple bubble with the yellow smiley. Modern: the same bubble, flat, with a
    // plain smile. Both get lighter in dark mode, to stand out on a dark Dock.
    static func image(_ size: CGFloat, modern: Bool, dark: Bool) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let s = size
            let (top, bottom): (UInt32, UInt32) = modern ? (dark ? (0xC4B0FF, 0x8F70F0) : (0x8A68F0, 0x5A35C4)) : (dark ? (0xD2BDF5, 0x8E5FC8) : (0x9D7BC9, 0x5B2C8F))
            let r = NSRect(x: s * 0.03, y: s * 0.05, width: s * 0.94, height: s * 0.74), rad = s * 0.11
            let bubble = NSBezierPath()
            bubble.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.minY + rad), radius: rad, startAngle: 180, endAngle: 270)
            bubble.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.minY + rad), radius: rad, startAngle: 270, endAngle: 360)
            bubble.appendArc(withCenter: NSPoint(x: r.maxX - rad, y: r.maxY - rad), radius: rad, startAngle: 0, endAngle: 90)
            bubble.line(to: NSPoint(x: r.minX + r.width * 0.42, y: r.maxY))
            bubble.line(to: NSPoint(x: r.minX + r.width * 0.2, y: s * 0.97))
            bubble.line(to: NSPoint(x: r.minX + r.width * 0.22, y: r.maxY))
            bubble.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.maxY - rad), radius: rad, startAngle: 90, endAngle: 180)
            bubble.close()
            NSGraphicsContext.saveGraphicsState()
            bubble.addClip()
            NSGradient(starting: color(top), ending: color(bottom))?.draw(from: .zero, to: NSPoint(x: 0, y: s), options: [])
            NSGraphicsContext.restoreGraphicsState()

            if modern {
                let ink = dark ? color(0x24174E) : .white
                ink.set()
                for x in [0.29, 0.59] { NSBezierPath(ovalIn: NSRect(x: s * x, y: s * 0.25, width: s * 0.12, height: s * 0.15)).fill() }
                smile(NSRect(x: s * 0.27, y: s * 0.24, width: s * 0.46, height: s * 0.38), max(1.4, s * 0.085), .round)
                return true
            }
            // The Available smiley (Status in Icons.cs).
            let f = s * 0.56, x = s * 0.22, y = s * 0.12
            let face = NSBezierPath(ovalIn: NSRect(x: x + f * 0.06, y: y + f * 0.06, width: f * 0.86, height: f * 0.86))
            NSGradient(starting: color(0xFFEDA5), ending: color(0xFFD21F))?.draw(in: face, angle: 60)
            color(0xA58814).set()
            face.lineWidth = max(1, f / 16)
            face.stroke()
            color(0x302010).set()
            for e in [0.31, 0.57] { NSBezierPath(ovalIn: NSRect(x: x + f * e, y: y + f * 0.28, width: f * 0.1, height: f * 0.16)).fill() }
            smile(NSRect(x: x + f * 0.27, y: y + f * 0.38, width: f * 0.44, height: f * 0.34), max(1, f / 13), .butt)
            return true
        }
    }

    private static func smile(_ r: NSRect, _ width: CGFloat, _ ends: NSBezierPath.LineCapStyle) {
        let p = NSBezierPath()
        p.appendArc(withCenter: .zero, radius: 0.5, startAngle: 25, endAngle: 155)
        p.transform(using: AffineTransform(m11: r.width, m12: 0, m21: 0, m22: r.height, tX: r.midX, tY: r.midY))
        p.lineWidth = width
        p.lineCapStyle = ends
        p.stroke()
    }

    private static func color(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
