// Генератор іконки застосунку (AppIcon.iconset). Запускається з build.sh.
import AppKit

func drawIcon(size s: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
        let bg = rect.insetBy(dx: s * 0.098, dy: s * 0.098)
        let path = NSBezierPath(roundedRect: bg, xRadius: bg.width * 0.225, yRadius: bg.width * 0.225)
        let top = NSColor(calibratedRed: 0.14, green: 0.19, blue: 0.27, alpha: 1)
        let bottom = NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.10, alpha: 1)
        NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)

        let green = NSColor.systemGreen
        let c = CGPoint(x: s / 2, y: s / 2 - s * 0.01)
        let r = bg.width * 0.30
        let pTop = CGPoint(x: c.x, y: c.y + r * 0.95)
        let pL = CGPoint(x: c.x - r * 0.95, y: c.y - r * 0.65)
        let pR = CGPoint(x: c.x + r * 0.95, y: c.y - r * 0.65)

        green.withAlphaComponent(0.85).setStroke()
        let lines = NSBezierPath()
        lines.lineWidth = s * 0.024
        lines.lineCapStyle = .round
        lines.lineJoinStyle = .round
        lines.move(to: pTop)
        lines.line(to: pL)
        lines.line(to: pR)
        lines.close()
        lines.stroke()

        let nr = s * 0.068
        // «пульс» навколо верхнього вузла
        green.withAlphaComponent(0.35).setStroke()
        let ring = NSBezierPath(ovalIn: CGRect(x: pTop.x - nr * 1.9, y: pTop.y - nr * 1.9,
                                               width: nr * 3.8, height: nr * 3.8))
        ring.lineWidth = s * 0.014
        ring.stroke()

        green.setFill()
        for p in [pTop, pL, pR] {
            NSBezierPath(ovalIn: CGRect(x: p.x - nr, y: p.y - nr, width: nr * 2, height: nr * 2)).fill()
        }
        return true
    }
}

func writePNG(pixels: Int, to url: URL) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIcon(size: CGFloat(pixels)).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try? data.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    writePNG(pixels: px, to: out.appendingPathComponent(name + ".png"))
}
