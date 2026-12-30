// Draws the DMG window's picture (640 × 400 points): `swift scripts/dmg/background.swift <out folder>` writes
// background.png and background@2x.png. scripts/release.sh doesn't run it; background.tiff is kept in the repo.
import AppKit

let out = CommandLine.arguments[1]
let size = NSSize(width: 640, height: 400)

func draw() {
    let all = NSRect(origin: .zero, size: size)
    NSColor(srgbRed: 0.985, green: 0.986, blue: 0.995, alpha: 1).setFill()
    all.fill()
    // The setup's own light: blue from the top left, pink from the bottom right.
    func glow(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        NSGradient(starting: color, ending: color.withAlphaComponent(0))!
            .draw(fromCenter: NSPoint(x: x, y: y), radius: 0, toCenter: NSPoint(x: x, y: y), radius: radius, options: [])
    }
    glow(0.88, 0.91, 1.0, 40, 400, 430)
    glow(0.99, 0.90, 0.97, 620, 0, 400)

    func text(_ s: String, _ y: CGFloat, _ font: NSFont, _ white: CGFloat) {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: white, alpha: 1), .kern: -0.2]
        let w = (s as NSString).size(withAttributes: a).width
        (s as NSString).draw(at: NSPoint(x: (size.width - w) / 2, y: y), withAttributes: a)
    }
    text("Drag MOSS Mail to Applications", 330, .systemFont(ofSize: 23, weight: .bold), 0.13)
    text("Then open it from there", 306, .systemFont(ofSize: 13.5, weight: .regular), 0.42)

    // The arrow between the two icons (their centers are 200 from the top).
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 281, y: 200))
    arrow.line(to: NSPoint(x: 357, y: 200))
    arrow.move(to: NSPoint(x: 341, y: 216))
    arrow.line(to: NSPoint(x: 358, y: 200))
    arrow.line(to: NSPoint(x: 341, y: 184))
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor(srgbRed: 0.243, green: 0.388, blue: 0.867, alpha: 1).setStroke()
    arrow.stroke()
}

for scale in [1, 2] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 400 * scale, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.current?.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/background\(scale == 2 ? "@2x" : "").png"))
}
