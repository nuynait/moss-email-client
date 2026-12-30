// Menu bar icon directions in the app icon's Fold look (2026-12-24, after the user picked the "C glass" app icon).
// Each one is drawn the way the app would draw it (18 pt tall, CoreGraphics), in its four states, on a light and
// a dark menu bar next to system icons.
// Run: cd design/icon && swift menubar.swift   → menubar/*.png
import AppKit
import CoreGraphics

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}
func roundRect(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func roundedPoly(_ pts: [CGPoint], _ r: CGFloat) -> CGPath {
    let p = CGMutablePath(), n = pts.count
    p.move(to: CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2))
    for i in 0..<n { p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: r) }
    p.closeSubpath()
    return p
}
let ends: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

// MARK: Directions and states

enum Variant: String, CaseIterable {
    case current, solid, facets, flap, pink, glass
    var title: String {
        switch self {
        case .current: "Now (the first icon's envelope)"
        case .solid: "1 · Solid fold"
        case .facets: "2 · Faceted fold"
        case .flap: "3 · Outline + solid flap"
        case .pink: "4 · Pink flap"
        case .glass: "5 · Mini glass"
        }
    }
}
enum Status { case clear, newResponse(Int), replyOwed(Int), attention }
let statuses: [Status] = [.clear, .newResponse(3), .replyOwed(12), .attention]

/// The menu bar's ink: a template image comes out near-black on a light bar and white on a dark one.
func ink(_ dark: Bool) -> CGColor { dark ? rgb(0xFFFFFF, 0.92) : rgb(0x000000, 0.84) }
/// Status colours, a shade deeper on a light bar so yellow still reads there.
func accent(_ s: Status, _ dark: Bool) -> CGColor? {
    switch s {
    case .clear: nil
    case .newResponse: dark ? rgb(0xF5D547) : rgb(0xDDA200)
    case .replyOwed: dark ? rgb(0xFF9548) : rgb(0xF0701A)
    case .attention: dark ? rgb(0xFF5F57) : rgb(0xE0362C)
    }
}
func count(_ s: Status) -> Int {
    switch s { case .newResponse(let n), .replyOwed(let n): n; default: 0 }
}
func faded(_ c: CGColor, _ a: CGFloat) -> CGColor { c.copy(alpha: c.alpha * a)! }

// MARK: The Fold envelope at 18 pt (the app icon's geometry, scaled)

let H: CGFloat = 18
let E = CGRect(x: 1.5, y: 3, width: 17, height: 12)
struct Geo {
    let e: CGRect
    var s: CGFloat { e.height / 456 }
    var o: CGFloat { 40 * s }
    var c: CGPoint { CGPoint(x: e.midX, y: e.minY + 222 * s) }
    var apex: CGPoint { CGPoint(x: e.midX, y: e.minY + 250 * s) }
    var tip: CGPoint { CGPoint(x: e.midX, y: e.minY + 166 * s) }
    var env: CGPath { roundRect(e, 2.5) }
    var left: CGPath { roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), c, CGPoint(x: e.minX - o, y: e.maxY + o)], 30 * s) }
    var right: CGPath { roundedPoly([CGPoint(x: e.maxX + o, y: e.maxY + o), c, CGPoint(x: e.maxX + o, y: e.minY - o)], 30 * s) }
    var pocket: CGPath { roundedPoly([CGPoint(x: e.minX - o, y: e.minY - o), CGPoint(x: e.maxX + o, y: e.minY - o), apex], 34 * s) }
    var flap: CGPath { roundedPoly([CGPoint(x: e.minX - o, y: e.maxY + o), tip, CGPoint(x: e.maxX + o, y: e.maxY + o)], 40 * s) }
}
let G = Geo(e: E)

func badgeWidth(_ s: Status) -> CGFloat { let n = count(s); return n == 0 ? 0 : (n > 9 ? 13 : 10) }
func glyphWidth(_ v: Variant, _ s: Status) -> CGFloat {
    if v == .current { return count(s) > 0 ? 18 + badgeWidth(s) - 3 : 22 }
    if count(s) > 0 { return E.maxX + badgeWidth(s) - 3.5 }
    if case .attention = s { return 22 }
    return 20
}

func fill(_ ctx: CGContext, _ p: CGPath, _ c: CGColor, clip: CGPath? = nil, copy: Bool = false) {
    ctx.saveGState()
    if let clip { ctx.addPath(clip); ctx.clip() }
    if copy { ctx.setBlendMode(.copy) }
    ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
    ctx.restoreGState()
}
func fillGrad(_ ctx: CGContext, _ p: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, clip: CGPath) {
    ctx.saveGState(); ctx.addPath(clip); ctx.clip(); ctx.setBlendMode(.copy); ctx.addPath(p); ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: from, end: to, options: ends)
    ctx.restoreGState()
}
/// Clears a line of width w along the path (inside `clip`, outside `except`): the gaps between the folds. The pocket's
/// edges stop at the flap, which lies over it as in the app icon.
func cut(_ ctx: CGContext, _ p: CGPath, _ w: CGFloat, clip: CGPath, except: CGPath? = nil) {
    ctx.saveGState(); ctx.addPath(clip); ctx.clip()
    if let except { ctx.addRect(CGRect(x: -50, y: -50, width: 200, height: 200)); ctx.addPath(except); ctx.clip(using: .evenOdd) }
    ctx.setBlendMode(.clear); ctx.setLineWidth(w); ctx.setLineJoin(.round); ctx.addPath(p); ctx.strokePath()
    ctx.restoreGState()
}

/// Draws one glyph with its origin at (0, 0), 18 pt tall.
func drawGlyph(_ ctx: CGContext, _ v: Variant, _ s: Status, dark: Bool) {
    let width = glyphWidth(v, s)
    let ink = ink(dark)
    let acc = accent(s, dark)
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setLineJoin(.round); ctx.setLineCap(.round)
    var mark = acc ?? ink    // badge and dot colour
    switch v {
    case .current:
        // The app's glyph today (HelpAndMenuBar.swift): the whole glyph takes the status colour.
        var col = ink
        switch s {
        case .clear: break
        case .newResponse: col = rgb(0xF5D547)
        case .replyOwed: col = rgb(0xFF9548)
        case .attention: col = dark ? rgb(0xFF453A) : rgb(0xFF3B30)
        }
        mark = col
        let env = CGRect(x: 1.75, y: 1.75, width: 16.5, height: 11.5)
        ctx.setLineWidth(1.5); ctx.setStrokeColor(col)
        ctx.addPath(roundRect(env, 2.2)); ctx.strokePath()
        ctx.move(to: CGPoint(x: env.minX + 1.2, y: env.maxY - 1.0))
        ctx.addLine(to: CGPoint(x: env.midX, y: env.minY + env.height * 0.42))
        ctx.addLine(to: CGPoint(x: env.maxX - 1.2, y: env.maxY - 1.0))
        ctx.strokePath()
        ctx.setFillColor(col); ctx.fill(CGRect(x: env.midX - 1.75, y: env.minY + 1.6, width: 3.5, height: 1.4))
    case .solid:
        // One solid shape; the folds are thin cuts. The flap takes the status colour.
        fill(ctx, G.env, ink)
        if let acc { fill(ctx, G.flap, acc, clip: G.env, copy: true) }
        cut(ctx, G.pocket, 1.1, clip: G.env, except: G.flap)
        cut(ctx, G.flap, 1.1, clip: G.env)
    case .facets:
        // The app icon's facets in one ink at three strengths: sides faint, pocket middle, flap full.
        fill(ctx, G.left, faded(ink, 0.40), clip: G.env, copy: true)
        fill(ctx, G.right, faded(ink, 0.40), clip: G.env, copy: true)
        fill(ctx, G.pocket, faded(ink, 0.68), clip: G.env, copy: true)
        fill(ctx, G.flap, acc ?? ink, clip: G.env, copy: true)
        cut(ctx, G.pocket, 0.9, clip: G.env, except: G.flap)
        cut(ctx, G.flap, 0.9, clip: G.env)
    case .flap, .pink:
        // An outline with the pocket's lines; the flap is solid (pink in 4).
        // The pocket's lines run from the corners, clipped to inside the outline so the corners stay clean.
        ctx.saveGState(); ctx.addPath(roundRect(E.insetBy(dx: 1.2, dy: 1.2), 1.4)); ctx.clip()
        ctx.setStrokeColor(ink); ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: E.minX, y: E.minY)); ctx.addLine(to: G.apex)
        ctx.addLine(to: CGPoint(x: E.maxX, y: E.minY)); ctx.strokePath()
        ctx.restoreGState()
        if let acc {
            fill(ctx, G.flap, acc, clip: G.env, copy: true)
        } else if v == .pink {
            fillGrad(ctx, G.flap, dark ? [rgb(0xFF9AD2), rgb(0xE0479E)] : [rgb(0xE6509F), rgb(0xC2298A)],
                     from: CGPoint(x: E.midX, y: E.maxY), to: G.tip, clip: G.env)
        } else {
            fill(ctx, G.flap, ink, clip: G.env, copy: true)
        }
        cut(ctx, G.flap, 1.6, clip: G.env)
        ctx.setStrokeColor(ink); ctx.setLineWidth(1.4)
        ctx.addPath(roundRect(E.insetBy(dx: 0.7, dy: 0.7), 1.9)); ctx.strokePath()
    case .glass:
        // A tiny colour copy of the app icon's envelope (not a template).
        let mid = CGPoint(x: 0, y: E.midY)
        fillGrad(ctx, G.left, [rgb(0x7088FF), rgb(0x4A63E6)], from: CGPoint(x: E.minX, y: mid.y), to: G.c, clip: G.env)
        fillGrad(ctx, G.right, [rgb(0xE552B8), rgb(0xA25CF0)], from: CGPoint(x: E.maxX, y: E.minY), to: G.c, clip: G.env)
        fillGrad(ctx, G.pocket, [rgb(0xF4A2DA), rgb(0xB9A6F4)], from: CGPoint(x: E.maxX, y: E.minY), to: CGPoint(x: E.minX, y: G.apex.y), clip: G.env)
        if let acc { fill(ctx, G.flap, acc, clip: G.env, copy: true) } else {
            fillGrad(ctx, G.flap, [rgb(0xFF92CD), rgb(0xD63A95)], from: CGPoint(x: E.midX, y: E.maxY), to: G.tip, clip: G.env)
        }
        cut(ctx, G.pocket, 0.7, clip: G.env, except: G.flap)
        cut(ctx, G.flap, 0.7, clip: G.env)
        ctx.setStrokeColor(dark ? rgb(0xFFFFFF, 0.45) : rgb(0x1A1A40, 0.22)); ctx.setLineWidth(0.6)
        ctx.addPath(roundRect(E.insetBy(dx: 0.3, dy: 0.3), 2.2)); ctx.strokePath()
    }
    // Badge or dot, cut out of the glyph (same as the app today).
    let n = count(s)
    let envMax = v == .current ? CGPoint(x: 18.25, y: 13.25) : CGPoint(x: E.maxX, y: E.maxY)
    if case .attention = s {
        let c = CGPoint(x: envMax.x - 0.2, y: envMax.y - 0.2), r: CGFloat = 3.2
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: c.x - r - 1.4, y: c.y - r - 1.4, width: (r + 1.4) * 2, height: (r + 1.4) * 2))
        ctx.setBlendMode(.normal); ctx.setFillColor(mark)
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    } else if n > 0 {
        let bw = badgeWidth(s)
        let pill = CGRect(x: width - bw, y: H - 10.5, width: bw, height: 10)
        ctx.setBlendMode(.clear)
        ctx.addPath(roundRect(pill.insetBy(dx: -1.3, dy: -1.3), 6.3)); ctx.fillPath()
        ctx.setBlendMode(.normal); ctx.setFillColor(mark)
        ctx.addPath(roundRect(pill, 5)); ctx.fillPath()
        let label = n > 9 ? "9+" : "\(n)"
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .heavy), .foregroundColor: NSColor.black])
        let size = text.size()
        text.draw(at: CGPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2 + 0.3))
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// MARK: Menu bar mock-ups

func bar(_ ctx: CGContext, _ r: CGRect, dark: Bool) {
    ctx.saveGState(); ctx.addPath(roundRect(r, 7)); ctx.clip()
    let colors = dark ? [rgb(0x262842), rgb(0x1A1B2C)] : [rgb(0xF1F2F8), rgb(0xE3E6F1)]
    ctx.drawLinearGradient(gradient(colors), start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
    ctx.restoreGState()
}
func symbol(_ ctx: CGContext, _ name: String, x: CGFloat, midY: CGFloat, color: CGColor) -> CGFloat {
    let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return 0 }
    let r = CGRect(x: x, y: midY - img.size.height / 2, width: img.size.width, height: img.size.height)
    ctx.saveGState(); ctx.beginTransparencyLayer(in: r.insetBy(dx: -2, dy: -2), auxiliaryInfo: nil)
    img.draw(in: r)
    ctx.setBlendMode(.sourceIn); ctx.setFillColor(color); ctx.fill(r.insetBy(dx: -2, dy: -2))
    ctx.endTransparencyLayer(); ctx.restoreGState()
    return img.size.width
}
let barH: CGFloat = 24
func snippetWidth(_ v: Variant, _ s: Status) -> CGFloat { 12 + 16 + 12 + glyphWidth(v, s) + 12 + 25 + 12 }
/// wifi · MOSS · battery on a menu bar.
func snippet(_ ctx: CGContext, _ v: Variant, _ s: Status, at o: CGPoint, dark: Bool) {
    let w = snippetWidth(v, s)
    bar(ctx, CGRect(x: o.x, y: o.y, width: w, height: barH), dark: dark)
    let mid = o.y + barH / 2
    var x = o.x + 12
    x += symbol(ctx, "wifi", x: x, midY: mid, color: ink(dark)) + 12
    ctx.saveGState(); ctx.translateBy(x: x, y: mid - H / 2); drawGlyph(ctx, v, s, dark: dark); ctx.restoreGState()
    x += glyphWidth(v, s) + 12
    _ = symbol(ctx, "battery.75percent", x: x, midY: mid, color: ink(dark))
}

func canvas(_ w: CGFloat, _ h: CGFloat, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    draw(ctx)
    NSGraphicsContext.current = nil
    return ctx.makeImage()!
}
func save(_ img: CGImage, _ name: String) {
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "menubar/\(name).png"))
}
try? FileManager.default.createDirectory(atPath: "menubar", withIntermediateDirectories: true)

// Per direction: the four states on a light and a dark bar (@2x, shown at half size), and a 6× close-up.
let gap: CGFloat = 14
for v in Variant.allCases {
    for dark in [false, true] {
        let w = statuses.map { snippetWidth(v, $0) }.reduce(0, +) + gap * CGFloat(statuses.count - 1)
        save(canvas(w, barH, scale: 2) { ctx in
            var x: CGFloat = 0
            for s in statuses { snippet(ctx, v, s, at: CGPoint(x: x, y: 0), dark: dark); x += snippetWidth(v, s) + gap }
        }, "\(v.rawValue)-\(dark ? "dark" : "light")")
    }
    let z: CGFloat = 6, tile = CGSize(width: 22 * z + 36, height: H * z + 24)
    save(canvas(tile.width * 2 + 12, tile.height, scale: 2) { ctx in
        for (i, dark) in [false, true].enumerated() {
            let r = CGRect(x: CGFloat(i) * (tile.width + 12), y: 0, width: tile.width, height: tile.height)
            bar(ctx, r, dark: dark)
            ctx.saveGState()
            ctx.translateBy(x: r.minX + (r.width - glyphWidth(v, .clear) * z) / 2, y: r.minY + 12)
            ctx.scaleBy(x: z, y: z)
            drawGlyph(ctx, v, .clear, dark: dark)
            ctx.restoreGState()
        }
    }, "\(v.rawValue)-zoom")
}
print("ok")
