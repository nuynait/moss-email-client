import AppKit
import CoreGraphics

let S: CGFloat = 1024
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// Superellipse (n = 5) "squircle" of the macOS icon grid: 824 x 824 centered.
func squircle(_ rect: CGRect, n: CGFloat = 5.0) -> CGPath {
    let p = CGMutablePath()
    let cx = rect.midX, cy = rect.midY, a = rect.width / 2, b = rect.height / 2
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * (ct >= 0 ? 1 : -1) * pow(abs(ct), 2 / n)
        let y = cy + b * (st >= 0 ? 1 : -1) * pow(abs(st), 2 / n)
        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

func gradient(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}

/// Four-point spark with concave sides.
func spark(_ c: CGPoint, _ r: CGFloat, waist: CGFloat = 0.18) -> CGPath {
    let p = CGMutablePath()
    let w = r * waist
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    p.closeSubpath()
    return p
}

func roundedRect(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }

let body = CGRect(x: 100, y: 100, width: 824, height: 824)

/// A rounded rect with continuous ("squircle") corners, as macOS draws app icons: 824 body, radius 185.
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

func render(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setAllowsAntialiasing(true); ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    draw(ctx)
    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
}

/// The body: drop shadow, fill (gradient), inner top highlight, hairline edge.
func drawBody(_ ctx: CGContext, top: UInt32, bottom: UInt32, edge: CGColor, highlight: CGFloat = 0.16, shadow: CGFloat = 0.32) {
    let path = continuous(body)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, shadow))
    ctx.addPath(path); ctx.setFillColor(rgb(bottom)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(top), rgb(bottom)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // soft light from the top
    ctx.drawRadialGradient(gradient([rgb(0xFFFFFF, highlight), rgb(0xFFFFFF, 0)]), startCenter: CGPoint(x: 512, y: 1010), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 1010), endRadius: 620, options: [])
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(continuous(body.insetBy(dx: 1, dy: 1), 184)); ctx.setStrokeColor(edge); ctx.setLineWidth(2); ctx.strokePath()
    ctx.restoreGState()
}

func glowSpark(_ ctx: CGContext, _ c: CGPoint, _ r: CGFloat, colors: [CGColor], glow: CGColor, glowBlur: CGFloat = 40, waist: CGFloat = 0.18) {
    let sp = spark(c, r, waist: waist)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: glowBlur, color: glow)
    ctx.addPath(sp); ctx.setFillColor(colors.last!); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(sp); ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: CGPoint(x: c.x - r, y: c.y + r), end: CGPoint(x: c.x + r, y: c.y - r), options: [])
    ctx.restoreGState()
}

// 1. Indigo body, open envelope, a pink spark rising out of it (the agent at work in the mail).
render("cand-1-1024.png") { ctx in
    drawBody(ctx, top: 0x7189FF, bottom: 0x3936BE, edge: rgb(0xFFFFFF, 0.10), highlight: 0.20)
    // the envelope at 86 %, centered on the body
    ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: 0.86, y: 0.86); ctx.translateBy(x: -512, y: -525)
    let L: CGFloat = 236, R: CGFloat = 788, B: CGFloat = 250, T: CGFloat = 590, apex: CGFloat = 800
    // back: open flap (triangle) and the inside
    let back = CGMutablePath()
    back.move(to: CGPoint(x: L, y: B + 60)); back.addLine(to: CGPoint(x: L, y: T)); back.addLine(to: CGPoint(x: 512, y: apex))
    back.addLine(to: CGPoint(x: R, y: T)); back.addLine(to: CGPoint(x: R, y: B + 60)); back.closeSubpath()
    let backR = back.copy(strokingWithWidth: 56, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let backShape = CGMutablePath(); backShape.addPath(back); backShape.addPath(backR)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x14105A, 0.35))
    ctx.addPath(back); ctx.addPath(backR); ctx.setFillColor(rgb(0xC9D1FF)); ctx.fillPath(using: .winding)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(back); ctx.addPath(backR); ctx.clip(using: .winding)
    ctx.drawLinearGradient(gradient([rgb(0xDDE2FF), rgb(0x8E9AEE)]), start: CGPoint(x: 512, y: apex), end: CGPoint(x: 512, y: B), options: [])
    ctx.restoreGState()
    // spark between the back and the front pocket
    glowSpark(ctx, CGPoint(x: 512, y: 604), 176, colors: [rgb(0xFFA6DA), rgb(0xD92C95)], glow: rgb(0xE0359E, 0.5), glowBlur: 34, waist: 0.15)
    // front pocket with a V-shaped top edge
    let front = CGMutablePath()
    front.move(to: CGPoint(x: L, y: B)); front.addLine(to: CGPoint(x: L, y: T)); front.addLine(to: CGPoint(x: 512, y: 410))
    front.addLine(to: CGPoint(x: R, y: T)); front.addLine(to: CGPoint(x: R, y: B)); front.closeSubpath()
    let frontR = front.copy(strokingWithWidth: 56, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 26, color: rgb(0x2A1C8A, 0.30))
    ctx.addPath(front); ctx.addPath(frontR); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath(using: .winding)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(front); ctx.addPath(frontR); ctx.clip(using: .winding)
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xE8ECFF)]), start: CGPoint(x: 512, y: T), end: CGPoint(x: 512, y: B), options: [])
    ctx.restoreGState()
}

// 2. Dark body, monogram: an envelope flap that is also an "M", indigo to pink.
render("cand-2-1024.png") { ctx in
    drawBody(ctx, top: 0x232650, bottom: 0x0D0E1C, edge: rgb(0xFFFFFF, 0.12), highlight: 0.10, shadow: 0.38)
    // glow pool
    ctx.saveGState()
    ctx.addPath(continuous(body)); ctx.clip()
    ctx.drawRadialGradient(gradient([rgb(0x3E63DD, 0.55), rgb(0x3E63DD, 0)]), startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 470), endRadius: 430, options: [])
    ctx.restoreGState()
    // M = left stem, flap V, right stem
    let m = CGMutablePath()
    m.move(to: CGPoint(x: 262, y: 300))
    m.addLine(to: CGPoint(x: 262, y: 690))
    m.addLine(to: CGPoint(x: 512, y: 470))
    m.addLine(to: CGPoint(x: 762, y: 690))
    m.addLine(to: CGPoint(x: 762, y: 300))
    let stroked = m.copy(strokingWithWidth: 108, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 50, color: rgb(0x6E86FF, 0.65))
    ctx.addPath(stroked); ctx.setFillColor(rgb(0x5B74F0)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(stroked); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x8EA2FF), rgb(0x5B6CF2), rgb(0xC048D8), rgb(0xFF6FC0)], [0, 0.45, 0.8, 1]),
                           start: CGPoint(x: 230, y: 740), end: CGPoint(x: 800, y: 260), options: [])
    ctx.restoreGState()
    // spark above the V
    glowSpark(ctx, CGPoint(x: 512, y: 735), 92, colors: [rgb(0xFFD0EA), rgb(0xFF6FC0)], glow: rgb(0xFF5FB8, 0.75), glowBlur: 44, waist: 0.16)
}

// 3. Light body, indigo envelope, pink spark badge.
render("cand-3-1024.png") { ctx in
    drawBody(ctx, top: 0xFFFFFF, bottom: 0xE9EDFB, edge: rgb(0x000000, 0.10), highlight: 0.0, shadow: 0.28)
    let env = CGRect(x: 212, y: 290, width: 600, height: 430)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: rgb(0x2B3FB0, 0.35))
    ctx.addPath(roundedRect(env, 78)); ctx.setFillColor(rgb(0x3E63DD)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(roundedRect(env, 78)); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x6F8BFF), rgb(0x3E63DD), rgb(0x3445B8)], [0, 0.5, 1]),
                           start: CGPoint(x: env.minX, y: env.maxY), end: CGPoint(x: env.maxX, y: env.minY), options: [])
    let flap = CGMutablePath()
    flap.move(to: CGPoint(x: env.minX + 44, y: env.maxY - 38))
    flap.addLine(to: CGPoint(x: 512, y: env.midY - 20))
    flap.addLine(to: CGPoint(x: env.maxX - 44, y: env.maxY - 38))
    ctx.addPath(flap); ctx.setStrokeColor(rgb(0xFFFFFF, 0.95)); ctx.setLineWidth(44); ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
    // badge: pink disc with a white spark, ringed in the body colour
    let bc = CGPoint(x: 770, y: 712), br: CGFloat = 132
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: bc.x - br - 22, y: bc.y - br - 22, width: (br + 22) * 2, height: (br + 22) * 2))
    ctx.setFillColor(rgb(0xF7F8FE)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgb(0xC2298A, 0.45))
    ctx.addEllipse(in: CGRect(x: bc.x - br, y: bc.y - br, width: br * 2, height: br * 2)); ctx.setFillColor(rgb(0xD63395)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: bc.x - br, y: bc.y - br, width: br * 2, height: br * 2)); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFF7CC8), rgb(0xC2298A)]), start: CGPoint(x: bc.x - br, y: bc.y + br), end: CGPoint(x: bc.x + br, y: bc.y - br), options: [])
    ctx.restoreGState()
    ctx.addPath(spark(bc, 82, waist: 0.16)); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
}
print("ok")
