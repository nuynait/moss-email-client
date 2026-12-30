// Six app icon directions (2026-12-23, after the user turned down the spark-in-envelope icon).
// Run: cd design/icon && swift variants.swift   → variants/v*-1024.png
import AppKit
import CoreGraphics
import CoreImage

let S: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let deg = CGFloat.pi / 180

/// A rounded rect with continuous corners, as macOS draws app icons (824 body, radius 185).
func continuous(_ rect: CGRect, _ radius: CGFloat = 185) -> CGPath {
    let r = min(radius, min(rect.width, rect.height) / 2 / 1.52866483)
    func tl(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * r, y: rect.minY + y * r) }
    func tr(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.maxX - x * r, y: rect.minY + y * r) }
    func br(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.maxX - x * r, y: rect.maxY - y * r) }
    func bl(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * r, y: rect.maxY - y * r) }
    let p = CGMutablePath()
    p.move(to: tl(1.52866483, 0))
    p.addLine(to: tr(1.52866471, 0))
    p.addCurve(to: tr(0.66993427, 0.06549600), control1: tr(1.08849323, 0), control2: tr(0.86840689, 0))
    p.addLine(to: tr(0.63149399, 0.07491100))
    p.addCurve(to: tr(0.07491176, 0.63149399), control1: tr(0.37282392, 0.16905899), control2: tr(0.16906013, 0.37282401))
    p.addCurve(to: tr(0, 1.52866483), control1: tr(0, 0.86840701), control2: tr(0, 1.08849299))
    p.addLine(to: br(0, 1.52866471))
    p.addCurve(to: br(0.06549569, 0.66993493), control1: br(0, 1.08849323), control2: br(0, 0.86840689))
    p.addLine(to: br(0.07491111, 0.63149399))
    p.addCurve(to: br(0.63149399, 0.07491111), control1: br(0.16905883, 0.37282392), control2: br(0.37282392, 0.16905883))
    p.addCurve(to: br(1.52866471, 0), control1: br(0.86840689, 0), control2: br(1.08849323, 0))
    p.addLine(to: bl(1.52866483, 0))
    p.addCurve(to: bl(0.66993397, 0.06549569), control1: bl(1.08849299, 0), control2: bl(0.86840701, 0))
    p.addLine(to: bl(0.63149399, 0.07491111))
    p.addCurve(to: bl(0.07491100, 0.63149399), control1: bl(0.37282401, 0.16905883), control2: bl(0.16906001, 0.37282392))
    p.addCurve(to: bl(0, 1.52866471), control1: bl(0, 0.86840689), control2: bl(0, 1.08849323))
    p.addLine(to: tl(0, 1.52866483))
    p.addCurve(to: tl(0.06549600, 0.66993397), control1: tl(0, 1.08849299), control2: tl(0, 0.86840701))
    p.addLine(to: tl(0.07491100, 0.63149399))
    p.addCurve(to: tl(0.63149399, 0.07491100), control1: tl(0.16906001, 0.37282401), control2: tl(0.37282401, 0.16906001))
    p.addCurve(to: tl(1.52866483, 0), control1: tl(0.86840701, 0), control2: tl(1.08849299, 0))
    p.closeSubpath()
    return p
}

func roundRect(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }

/// A polygon whose corners are rounded by r.
func roundedPoly(_ pts: [CGPoint], _ r: CGFloat) -> CGPath {
    let p = CGMutablePath(), n = pts.count
    p.move(to: CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2))
    for i in 0..<n { p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: r) }
    p.closeSubpath()
    return p
}

func newContext() -> CGContext {
    let c = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true); c.setShouldAntialias(true); c.interpolationQuality = .high
    return c
}
let ci = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
func blur(_ img: CGImage, _ sigma: CGFloat, saturation: CGFloat = 1, brightness: CGFloat = 0) -> CGImage {
    let out = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: sigma)
        .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputBrightnessKey: brightness])
        .cropped(to: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    return ci.createCGImage(out, from: out.extent)!
}
func render(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = newContext()
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "variants/\(name)-1024.png"))
}

// MARK: drawing helpers

func vgrad(_ ctx: CGContext, _ top: CGColor, _ bottom: CGColor, _ r: CGRect = body) {
    ctx.drawLinearGradient(gradient([top, bottom]), start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func glow(_ ctx: CGContext, _ c: CGPoint, _ r: CGFloat, _ color: UInt32, _ a: CGFloat) {
    ctx.drawRadialGradient(gradient([rgb(color, a), rgb(color, 0)]), startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
}
func topLight(_ ctx: CGContext, _ a: CGFloat) { glow(ctx, CGPoint(x: 512, y: 1010), 620, 0xFFFFFF, a) }

func fillGrad(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, locs: [CGFloat]? = nil) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient(colors, locs), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
func shadowFill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, _ offset: CGSize, _ blur: CGFloat, fill: CGColor) {
    ctx.saveGState(); ctx.setShadow(offset: offset, blur: blur, color: color)
    ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath(); ctx.restoreGState()
}
func innerShadow(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, _ offset: CGSize, _ blur: CGFloat) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let outer = CGMutablePath(); outer.addRect(CGRect(x: -2000, y: -2000, width: 5000, height: 5000)); outer.addPath(path)
    ctx.setShadow(offset: offset, blur: blur, color: color)
    ctx.addPath(outer); ctx.setFillColor(rgb(0x000000)); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
}
func stroked(_ path: CGPath, _ w: CGFloat, cap: CGLineCap = .round, join: CGLineJoin = .round) -> CGPath {
    path.copy(strokingWithWidth: w, lineCap: cap, lineJoin: join, miterLimit: 10)
}
func line(_ pts: [CGPoint]) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts); return p
}

/// The body: drop shadow, the fill (drawn by `fill`, clipped to the body), hairline edge.
func drawBody(_ ctx: CGContext, base: CGColor, edge: CGColor, shadow: CGFloat = 0.32, _ fill: (CGContext) -> Void) {
    let path = continuous(body)
    shadowFill(ctx, path, rgb(0x000000, shadow), CGSize(width: 0, height: -12), 28, fill: base)
    ctx.saveGState(); ctx.addPath(path); ctx.clip(); fill(ctx); ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(continuous(body.insetBy(dx: 1, dy: 1), 184)); ctx.setStrokeColor(edge); ctx.setLineWidth(2); ctx.strokePath()
    ctx.restoreGState()
}

// MARK: 1. Glass — a frosted-glass envelope over indigo and pink light (the macOS 26 layered look).

func glassBackdrop(_ c: CGContext) {
    vgrad(c, rgb(0x2E36A8), rgb(0x141550))
    glow(c, CGPoint(x: 280, y: 810), 500, 0x6382FF, 1.0)
    glow(c, CGPoint(x: 780, y: 280), 440, 0xFF4FA8, 0.95)
    glow(c, CGPoint(x: 790, y: 840), 320, 0x9A5CF5, 0.6)
    glow(c, CGPoint(x: 230, y: 250), 280, 0x3E63DD, 0.5)
}
render("v1-glass") { ctx in
    let b = newContext(); b.addPath(continuous(body)); b.clip(); glassBackdrop(b)
    let frosted = blur(b.makeImage()!, 30, saturation: 1.45, brightness: 0.10)
    drawBody(ctx, base: rgb(0x0E0F33), edge: rgb(0xFFFFFF, 0.12)) { c in glassBackdrop(c); topLight(c, 0.10) }
    let g = CGRect(x: 222, y: 280, width: 580, height: 416)
    let gp = continuous(g, 96)
    shadowFill(ctx, gp, rgb(0x05061A, 0.55), CGSize(width: 0, height: -24), 48, fill: rgb(0x0E0F33))
    ctx.saveGState(); ctx.addPath(gp); ctx.clip()
    ctx.draw(frosted, in: CGRect(x: 0, y: 0, width: S, height: S))
    ctx.setFillColor(rgb(0xFFFFFF, 0.12)); ctx.fill(g)
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.42), rgb(0xFFFFFF, 0.06), rgb(0xFFFFFF, 0.0), rgb(0xFFFFFF, 0.14)], [0, 0.45, 0.8, 1]),
                           start: CGPoint(x: 512, y: g.maxY), end: CGPoint(x: 512, y: g.minY), options: [])
    let a = CGPoint(x: g.minX + 64, y: g.maxY - 56), z = CGPoint(x: g.maxX - 64, y: g.maxY - 56), tip = CGPoint(x: 512, y: 470)
    let flap = line([CGPoint(x: g.minX, y: g.maxY), a, tip, z, CGPoint(x: g.maxX, y: g.maxY)])
    ctx.addPath(flap); ctx.closePath(); ctx.setFillColor(rgb(0xFFFFFF, 0.10)); ctx.fillPath()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x0A0B30, 0.35))
    ctx.addPath(line([a, tip, z])); ctx.setStrokeColor(rgb(0xFFFFFF, 0.94)); ctx.setLineWidth(28)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
    fillGrad(ctx, stroked(continuous(g.insetBy(dx: 1.5, dy: 1.5), 94), 3),
             [rgb(0xFFFFFF, 1.0), rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0.55)], from: CGPoint(x: 512, y: g.maxY), to: CGPoint(x: 512, y: g.minY))
}

// MARK: 2. Key — one key cap carrying an envelope, with a pink light (keyboard-first mail).

render("v2-key") { ctx in
    drawBody(ctx, base: rgb(0x2F3CB2), edge: rgb(0xFFFFFF, 0.12)) { c in vgrad(c, rgb(0x5E7AF7), rgb(0x2E3AB0)); topLight(c, 0.16) }
    let skirt = CGRect(x: 218, y: 192, width: 588, height: 582)
    let sp = continuous(skirt, 132)
    shadowFill(ctx, sp, rgb(0x0E1356, 0.55), CGSize(width: 0, height: -28), 52, fill: rgb(0xB4BCDB))
    fillGrad(ctx, sp, [rgb(0xF4F6FC), rgb(0xCDD3E9), rgb(0xA4ACD0)], from: CGPoint(x: 512, y: skirt.maxY), to: CGPoint(x: 512, y: skirt.minY), locs: [0, 0.55, 1])
    fillGrad(ctx, sp, [rgb(0x1A2060, 0.10), rgb(0x1A2060, 0), rgb(0x1A2060, 0), rgb(0x1A2060, 0.10)],
             from: CGPoint(x: skirt.minX, y: 0), to: CGPoint(x: skirt.maxX, y: 0), locs: [0, 0.22, 0.78, 1])
    let top = CGRect(x: 288, y: 318, width: 448, height: 422)
    let tp = continuous(top, 96)
    shadowFill(ctx, tp, rgb(0x6D78AE, 0.55), CGSize(width: 0, height: -5), 12, fill: rgb(0xF6F7FC))
    fillGrad(ctx, tp, [rgb(0xFFFFFF), rgb(0xEDF0FA)], from: CGPoint(x: 512, y: top.maxY), to: CGPoint(x: 512, y: top.minY))
    innerShadow(ctx, tp, rgb(0x3D4785, 0.18), CGSize(width: 0, height: -10), 20)
    // the envelope on the cap
    let e = CGRect(x: 372, y: 436, width: 280, height: 200)
    ctx.saveGState()
    ctx.setStrokeColor(rgb(0x3E63DD)); ctx.setLineWidth(26); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.addPath(continuous(e, 36)); ctx.strokePath()
    ctx.addPath(line([CGPoint(x: e.minX + 20, y: e.maxY - 16), CGPoint(x: 512, y: e.midY - 8), CGPoint(x: e.maxX - 20, y: e.maxY - 16)])); ctx.strokePath()
    ctx.restoreGState()
    // the light
    let led = CGRect(x: top.minX + 52, y: top.maxY - 86, width: 36, height: 36)
    shadowFill(ctx, CGPath(ellipseIn: led, transform: nil), rgb(0xFF3FA8, 0.95), .zero, 28, fill: rgb(0xF0479F))
    ctx.addEllipse(in: led.insetBy(dx: 11, dy: 11).offsetBy(dx: -4, dy: 4)); ctx.setFillColor(rgb(0xFFFFFF, 0.7)); ctx.fillPath()
}

// MARK: 3. Fold — a flat geometric envelope back with a pink flap, on a light body.

render("v3-fold") { ctx in
    drawBody(ctx, base: rgb(0xE9EDF8), edge: rgb(0x000000, 0.08), shadow: 0.26) { c in vgrad(c, rgb(0xFFFFFF), rgb(0xE8ECF8)) }
    let e = CGRect(x: 188, y: 264, width: 648, height: 456)
    let ep = continuous(e, 76)
    shadowFill(ctx, ep, rgb(0x2B3FB0, 0.32), CGSize(width: 0, height: -22), 42, fill: rgb(0x3E63DD))
    ctx.saveGState(); ctx.addPath(ep); ctx.clip()
    ctx.setFillColor(rgb(0x3E63DD)); ctx.fill(e)
    let c = CGPoint(x: 512, y: 486)
    fillGrad(ctx, roundedPoly([CGPoint(x: e.minX - 40, y: e.minY - 40), c, CGPoint(x: e.minX - 40, y: e.maxY + 40)], 30),
             [rgb(0x2C4AC4), rgb(0x3A5AD8)], from: CGPoint(x: e.minX, y: 0), to: c)
    fillGrad(ctx, roundedPoly([CGPoint(x: e.maxX + 40, y: e.maxY + 40), c, CGPoint(x: e.maxX + 40, y: e.minY - 40)], 30),
             [rgb(0x2C4AC4), rgb(0x3A5AD8)], from: CGPoint(x: e.maxX, y: 0), to: c)
    let pocket = roundedPoly([CGPoint(x: e.minX - 40, y: e.minY - 40), CGPoint(x: e.maxX + 40, y: e.minY - 40), CGPoint(x: 512, y: 514)], 34)
    shadowFill(ctx, pocket, rgb(0x14246E, 0.28), CGSize(width: 0, height: 8), 20, fill: rgb(0x587AF4))
    fillGrad(ctx, pocket, [rgb(0x6A89FA), rgb(0x4F70EC)], from: CGPoint(x: 512, y: 514), to: CGPoint(x: 512, y: e.minY))
    let flap = roundedPoly([CGPoint(x: e.minX - 40, y: e.maxY + 40), CGPoint(x: 512, y: 430), CGPoint(x: e.maxX + 40, y: e.maxY + 40)], 40)
    shadowFill(ctx, flap, rgb(0x5A0F3E, 0.38), CGSize(width: 0, height: -12), 26, fill: rgb(0xD63A95))
    fillGrad(ctx, flap, [rgb(0xFF86C6), rgb(0xE0479E), rgb(0xC2298A)], from: CGPoint(x: 512, y: e.maxY), to: CGPoint(x: 512, y: 430), locs: [0, 0.6, 1])
    ctx.restoreGState()
}

// MARK: 4. Draft — a message card whose last lines are pink: the agent writing (pink is agent text in the app).

render("v4-draft") { ctx in
    drawBody(ctx, base: rgb(0x3734B4), edge: rgb(0xFFFFFF, 0.12)) { c in
        vgrad(c, rgb(0x6A86FF), rgb(0x3532B2)); topLight(c, 0.16); glow(c, CGPoint(x: 820, y: 170), 380, 0xE0479E, 0.38)
    }
    ctx.saveGState(); ctx.translateBy(x: 524, y: 512); ctx.rotate(by: 8 * deg)
    ctx.addPath(continuous(CGRect(x: -250, y: -300, width: 500, height: 600), 72)); ctx.setFillColor(rgb(0xFFFFFF, 0.28)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.translateBy(x: 500, y: 506); ctx.rotate(by: -4 * deg)
    let fc = CGRect(x: -262, y: -300, width: 524, height: 600)
    shadowFill(ctx, continuous(fc, 72), rgb(0x1A1868, 0.45), CGSize(width: 0, height: -24), 50, fill: rgb(0xFFFFFF))
    fillGrad(ctx, continuous(fc, 72), [rgb(0xFFFFFF), rgb(0xF0F2FC)], from: CGPoint(x: 0, y: fc.maxY), to: CGPoint(x: 0, y: fc.minY))
    func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ col: CGColor) {
        ctx.addPath(roundRect(CGRect(x: x, y: y, width: w, height: h), h / 2)); ctx.setFillColor(col); ctx.fillPath()
    }
    let pad: CGFloat = 64
    let av = CGRect(x: fc.minX + pad, y: fc.maxY - pad - 96, width: 96, height: 96)
    fillGrad(ctx, CGPath(ellipseIn: av, transform: nil), [rgb(0x9DAEFF), rgb(0x3E63DD)], from: CGPoint(x: av.minX, y: av.maxY), to: CGPoint(x: av.maxX, y: av.minY))
    let tx = av.maxX + 30
    bar(tx, av.midY + 6, 214, 32, rgb(0x262A40, 0.88))
    bar(tx, av.midY - 40, 140, 24, rgb(0x9AA1BC, 0.75))
    let lx = fc.minX + pad, lw = fc.width - pad * 2
    for (y, f) in [(CGFloat(66), CGFloat(1.0)), (12, 0.92), (-42, 0.68)] { bar(lx, y, lw * f, 28, rgb(0xCDD2E2)) }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: rgb(0xE0479E, 0.45))
    for (y, f) in [(CGFloat(-128), CGFloat(0.96)), (-186, 0.56)] {
        let r = CGRect(x: lx, y: y, width: lw * f, height: 32)
        fillGrad(ctx, roundRect(r, 16), [rgb(0xF25AAE), rgb(0xC2298A)], from: CGPoint(x: r.minX, y: 0), to: CGPoint(x: r.maxX, y: 0))
    }
    ctx.addPath(roundRect(CGRect(x: lx + lw * 0.56 + 18, y: -202, width: 14, height: 64), 7)); ctx.setFillColor(rgb(0xC2298A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.restoreGState()
}

// MARK: 5. Orbit — an envelope with a ring and a pink satellite around it, on a night body (the mission system).

render("v5-orbit") { ctx in
    drawBody(ctx, base: rgb(0x06071A), edge: rgb(0xFFFFFF, 0.12), shadow: 0.38) { c in
        vgrad(c, rgb(0x1D2160), rgb(0x06071A)); glow(c, CGPoint(x: 512, y: 520), 440, 0x3E63DD, 0.55); topLight(c, 0.08)
        for (x, y, r) in [(CGFloat(232), CGFloat(770), CGFloat(4.5)), (788, 812, 3.5), (716, 236, 4), (276, 292, 3), (852, 640, 3), (196, 548, 2.5), (600, 860, 2.5)] {
            c.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)); c.setFillColor(rgb(0xFFFFFF, 0.65)); c.fillPath()
        }
    }
    var t = CGAffineTransform(translationX: 512, y: 512).rotated(by: -16 * deg)
    let ring = stroked(CGPath(ellipseIn: CGRect(x: -392, y: -126, width: 784, height: 252), transform: &t), 32)
    let ringColors = [rgb(0x7D93FF), rgb(0xB06CF2), rgb(0xFF6FC0)]
    let rf = CGPoint(x: 140, y: 620), rt = CGPoint(x: 890, y: 400)
    fillGrad(ctx, ring, ringColors, from: rf, to: rt)
    let e = CGRect(x: 320, y: 378, width: 384, height: 272)
    let ep = continuous(e, 56)
    shadowFill(ctx, ep, rgb(0x8FA3FF, 0.55), .zero, 70, fill: rgb(0xFFFFFF))
    fillGrad(ctx, ep, [rgb(0xFFFFFF), rgb(0xD7DEFF)], from: CGPoint(x: 512, y: e.maxY), to: CGPoint(x: 512, y: e.minY))
    ctx.saveGState()
    ctx.addPath(line([CGPoint(x: e.minX + 34, y: e.maxY - 30), CGPoint(x: 512, y: e.midY - 10), CGPoint(x: e.maxX - 34, y: e.maxY - 30)]))
    ctx.setStrokeColor(rgb(0x4A5FD8)); ctx.setLineWidth(22); ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
    // the near half of the ring passes in front
    ctx.saveGState()
    let near = CGMutablePath(); near.addRect(CGRect(x: -1200, y: -1200, width: 2400, height: 1200), transform: t)
    ctx.addPath(near); ctx.clip()
    shadowFill(ctx, ring, rgb(0x06071A, 0.55), CGSize(width: 0, height: -6), 14, fill: rgb(0xB06CF2))
    fillGrad(ctx, ring, ringColors, from: rf, to: rt)
    ctx.restoreGState()
    let th: CGFloat = -0.55
    let sat = CGPoint(x: 392 * cos(th), y: 126 * sin(th)).applying(t)
    let sr: CGFloat = 30
    shadowFill(ctx, CGPath(ellipseIn: CGRect(x: sat.x - sr, y: sat.y - sr, width: sr * 2, height: sr * 2), transform: nil),
               rgb(0xFF4FB0, 0.95), .zero, 34, fill: rgb(0xFF6FC0))
    ctx.addEllipse(in: CGRect(x: sat.x - 13, y: sat.y + 1, width: 14, height: 14)); ctx.setFillColor(rgb(0xFFFFFF, 0.75)); ctx.fillPath()
}

// MARK: 6. Stamp — a postage stamp with an envelope, a pink postmark across its corner.

render("v6-stamp") { ctx in
    drawBody(ctx, base: rgb(0x313EB6), edge: rgb(0xFFFFFF, 0.12)) { c in vgrad(c, rgb(0x5A75F7), rgb(0x303DB4)); topLight(c, 0.16) }
    ctx.saveGState(); ctx.translateBy(x: 488, y: 494); ctx.rotate(by: -7 * deg)
    let st = CGRect(x: -232, y: -282, width: 464, height: 564)
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 46, color: rgb(0x0E1356, 0.5))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.saveGState(); ctx.addRect(st); ctx.clip(); vgrad(ctx, rgb(0xFFFFFF), rgb(0xF0F2FA), st); ctx.restoreGState()
    ctx.setBlendMode(.destinationOut)
    let hr: CGFloat = 17
    func holes(_ a: CGPoint, _ b: CGPoint) {
        let len = hypot(b.x - a.x, b.y - a.y), n = max(1, Int((len / 46).rounded()))
        for k in 0...n {
            let f = CGFloat(k) / CGFloat(n)
            let p = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            ctx.addEllipse(in: CGRect(x: p.x - hr, y: p.y - hr, width: hr * 2, height: hr * 2))
        }
    }
    holes(CGPoint(x: st.minX, y: st.minY), CGPoint(x: st.maxX, y: st.minY))
    holes(CGPoint(x: st.minX, y: st.maxY), CGPoint(x: st.maxX, y: st.maxY))
    holes(CGPoint(x: st.minX, y: st.minY), CGPoint(x: st.minX, y: st.maxY))
    holes(CGPoint(x: st.maxX, y: st.minY), CGPoint(x: st.maxX, y: st.maxY))
    ctx.setFillColor(rgb(0x000000)); ctx.fillPath()
    ctx.endTransparencyLayer()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let panel = st.insetBy(dx: 46, dy: 46)
    fillGrad(ctx, roundRect(panel, 14), [rgb(0x627EFA), rgb(0x3A4ACB)], from: CGPoint(x: panel.minX, y: panel.maxY), to: CGPoint(x: panel.maxX, y: panel.minY))
    let e = CGRect(x: -128, y: -118, width: 256, height: 184)
    shadowFill(ctx, continuous(e, 30), rgb(0x161E78, 0.4), CGSize(width: 0, height: -10), 22, fill: rgb(0xFFFFFF))
    ctx.addPath(line([CGPoint(x: e.minX + 22, y: e.maxY - 20), CGPoint(x: 0, y: e.midY - 10), CGPoint(x: e.maxX - 22, y: e.maxY - 20)]))
    ctx.setStrokeColor(rgb(0x3E63DD)); ctx.setLineWidth(20); ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
    // postmark, clipped to the body
    ctx.saveGState(); ctx.addPath(continuous(body)); ctx.clip()
    ctx.setStrokeColor(rgb(0xF0479F, 0.95)); ctx.setLineCap(.round)
    let pm = CGPoint(x: 668, y: 706)
    ctx.setLineWidth(16); ctx.addEllipse(in: CGRect(x: pm.x - 112, y: pm.y - 112, width: 224, height: 224)); ctx.strokePath()
    ctx.setLineWidth(7); ctx.addEllipse(in: CGRect(x: pm.x - 82, y: pm.y - 82, width: 164, height: 164)); ctx.strokePath()
    ctx.setLineWidth(15)
    for y0 in [CGFloat(752), 706, 660] {
        let w = CGMutablePath()
        var x: CGFloat = 800
        w.move(to: CGPoint(x: x, y: y0))
        while x < 960 { x += 4; w.addLine(to: CGPoint(x: x, y: y0 + 15 * sin((x - 800) / 30))) }
        ctx.addPath(w); ctx.strokePath()
    }
    ctx.restoreGState()
}

// MARK: 7. Fold on glass — the Fold envelope on the Glass body (user 2026-12-23), as is, in white, and in frosted glass.

enum Facet { case left, right, pocket, flap }
struct FoldGeo { let e: CGRect; let c: CGPoint; let apex: CGPoint; let tip: CGPoint }
let full = CGRect(x: 0, y: 0, width: S, height: S)

/// The Fold envelope in `e`; `paint` fills each facet (already clipped to it).
func fold(_ ctx: CGContext, _ e: CGRect, shadow: CGColor, base: CGColor, pocketShadow: CGColor, flapShadow: CGColor,
          rim: Bool = false, paint: (CGContext, Facet, FoldGeo) -> Void) {
    let s = e.height / 456, o = 40 * s
    let g = FoldGeo(e: e, c: CGPoint(x: e.midX, y: e.minY + 222 * s), apex: CGPoint(x: e.midX, y: e.minY + 250 * s),
                    tip: CGPoint(x: e.midX, y: e.minY + 166 * s))
    let ep = continuous(e, 76 * s)
    shadowFill(ctx, ep, shadow, CGSize(width: 0, height: -24), 46, fill: base)
    ctx.saveGState(); ctx.addPath(ep); ctx.clip()
    ctx.setFillColor(base); ctx.fill(e)
    func facet(_ p: CGPath, _ f: Facet) { ctx.saveGState(); ctx.addPath(p); ctx.clip(); paint(ctx, f, g); ctx.restoreGState() }
    facet(roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), g.c, CGPoint(x: e.minX - o, y: e.maxY + o)], 30 * s), .left)
    facet(roundedPoly([CGPoint(x: e.maxX + o, y: e.maxY + o), g.c, CGPoint(x: e.maxX + o, y: e.minY - o)], 30 * s), .right)
    let pocket = roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), CGPoint(x: e.maxX + o, y: e.minY - o), g.apex], 34 * s)
    shadowFill(ctx, pocket, pocketShadow, CGSize(width: 0, height: 8), 20, fill: base)
    facet(pocket, .pocket)
    let flap = roundedPoly([CGPoint(x: e.minX - o, y: e.maxY + o), g.tip, CGPoint(x: e.maxX + o, y: e.maxY + o)], 40 * s)
    shadowFill(ctx, flap, flapShadow, CGSize(width: 0, height: -12), 26, fill: rgb(0xD63A95))
    facet(flap, .flap)
    ctx.restoreGState()
    if rim {
        fillGrad(ctx, stroked(continuous(e.insetBy(dx: 1.5, dy: 1.5), 76 * s - 1.5), 3), [rgb(0xFFFFFF, 0.95), rgb(0xFFFFFF, 0.12), rgb(0xFFFFFF, 0.4)],
                 from: CGPoint(x: e.midX, y: e.maxY), to: CGPoint(x: e.midX, y: e.minY))
    }
}
let ends: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
func pinkFlap(_ ctx: CGContext, _ g: FoldGeo, alpha: CGFloat = 1) {
    ctx.drawLinearGradient(gradient([rgb(0xFF86C6, alpha), rgb(0xE0479E, alpha), rgb(0xC2298A, alpha)], [0, 0.6, 1]),
                           start: CGPoint(x: g.e.midX, y: g.e.maxY), end: g.tip, options: ends)
}
func flatPaint(side: (UInt32, UInt32), pocket: (UInt32, UInt32)) -> (CGContext, Facet, FoldGeo) -> Void {
    return { ctx, f, g in
        switch f {
        case .left: ctx.drawLinearGradient(gradient([rgb(side.0), rgb(side.1)]), start: CGPoint(x: g.e.minX, y: 0), end: g.c, options: ends)
        case .right: ctx.drawLinearGradient(gradient([rgb(side.0), rgb(side.1)]), start: CGPoint(x: g.e.maxX, y: 0), end: g.c, options: ends)
        case .pocket: ctx.drawLinearGradient(gradient([rgb(pocket.0), rgb(pocket.1)]), start: g.apex, end: CGPoint(x: g.e.midX, y: g.e.minY), options: ends)
        case .flap: pinkFlap(ctx, g)
        }
    }
}
/// Draws the Glass body and returns its frosted backdrop.
func glassBody(_ ctx: CGContext) -> CGImage {
    let b = newContext(); b.addPath(continuous(body)); b.clip(); glassBackdrop(b)
    let frosted = blur(b.makeImage()!, 30, saturation: 1.45, brightness: 0.10)
    drawBody(ctx, base: rgb(0x0E0F33), edge: rgb(0xFFFFFF, 0.12)) { c in glassBackdrop(c); topLight(c, 0.10) }
    return frosted
}
let foldRect = CGRect(x: 188, y: 264, width: 648, height: 456)

render("v7a-fold-on-glass") { ctx in
    _ = glassBody(ctx)
    fold(ctx, foldRect, shadow: rgb(0x05061A, 0.55), base: rgb(0x3E63DD), pocketShadow: rgb(0x14246E, 0.28), flapShadow: rgb(0x5A0F3E, 0.38),
         paint: flatPaint(side: (0x2C4AC4, 0x3A5AD8), pocket: (0x6A89FA, 0x4F70EC)))
}
render("v7b-white-fold-on-glass") { ctx in
    _ = glassBody(ctx)
    fold(ctx, foldRect, shadow: rgb(0x05061A, 0.55), base: rgb(0xDCE1FA), pocketShadow: rgb(0x1A2470, 0.22), flapShadow: rgb(0x5A0F3E, 0.40),
         paint: flatPaint(side: (0xC3CAF2, 0xDDE2FB), pocket: (0xFFFFFF, 0xEEF1FD)))
}
render("v7c-glass-fold-on-glass") { ctx in
    let frosted = glassBody(ctx)
    fold(ctx, foldRect, shadow: rgb(0x05061A, 0.5), base: rgb(0x0E0F33), pocketShadow: rgb(0x0A0B30, 0.30), flapShadow: rgb(0x5A0F3E, 0.40), rim: true) { c, f, g in
        c.draw(frosted, in: full)
        switch f {
        case .left, .right: c.setFillColor(rgb(0xFFFFFF, 0.07)); c.fill(full)
        case .pocket:
            c.setFillColor(rgb(0xFFFFFF, 0.22)); c.fill(full)
            c.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.28), rgb(0xFFFFFF, 0)]), start: g.apex, end: CGPoint(x: g.e.midX, y: g.e.minY), options: [])
        case .flap: pinkFlap(c, g, alpha: 0.86)
        }
    }
}
print("ok")
