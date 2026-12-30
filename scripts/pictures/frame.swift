// Turns a window shot (drawn at twice the size) into a picture for the README or the guide:
//   frame.swift <in.png> <out.png> <width in pixels> window <mail|terminal>      the window with corners, lit buttons, shadow (README)
//   frame.swift <in.png> <out.png> <width in pixels> flat <mail|terminal>        the same without the shadow (the guide window draws its own)
//   frame.swift <in.png> <out.png> <width in pixels> crop <x,y,w,h in points>    a part of it with round corners
import AppKit

let a = CommandLine.arguments
let source = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: a[1])))!
let width = Int(a[3])!, shadowed = a[4] == "window", whole = a[4] != "crop"
let points = NSSize(width: CGFloat(source.pixelsWide) / 2, height: CGFloat(source.pixelsHigh) / 2)
let part: NSRect = {
    if whole { return NSRect(origin: .zero, size: points) }
    let n = a[5].split(separator: ",").map { Double($0)! }
    return NSRect(x: n[0], y: Double(points.height) - n[1] - n[3], width: n[2], height: n[3])
}()
// Room for the shadow.
let edge: CGFloat = shadowed ? 46 : 0
let canvas = NSSize(width: part.width + 2 * edge, height: part.height + 2 * edge)
let scale = CGFloat(width) / canvas.width
let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: Int((canvas.height * scale).rounded()), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
out.size = canvas
let context = NSGraphicsContext(bitmapImageRep: out)!
NSGraphicsContext.current = context
context.imageInterpolation = .high
let frame = NSRect(x: edge, y: edge, width: part.width, height: part.height)
let shape = NSBezierPath(roundedRect: frame, xRadius: whole ? 16 : 14, yRadius: whole ? 16 : 14)
if shadowed {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.32)
    shadow.shadowBlurRadius = 34 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.set()
    NSColor.white.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
}
NSGraphicsContext.saveGraphicsState()
shape.addClip()
let image = NSImage(size: points)
image.addRepresentation(source)
image.draw(in: frame, from: part, operation: .sourceOver, fraction: 1)
if whole {
    // A test window is never in front, so its buttons are grey.
    let mail = a[5] == "mail"
    for (i, c) in [(1.0, 0.373, 0.341), (0.996, 0.737, 0.180), (0.157, 0.784, 0.251)].enumerated() {
        let x = mail ? 26 + 23 * CGFloat(i) : 15.5 + 23 * CGFloat(i), y = mail ? 26 : 17 as CGFloat
        NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: edge + x - 7, y: edge + part.height - y - 7, width: 14, height: 14)).fill()
    }
}
NSGraphicsContext.restoreGraphicsState()
NSColor(white: 0.5, alpha: 0.35).setStroke()
shape.lineWidth = shadowed ? 1 : 2
shape.stroke()
context.flushGraphics()
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
