#!/usr/bin/env swift
//
// MOSS Mail's FIRST app icon (the Terminal look's amber envelope), drawn with CoreGraphics.
// Not the current icon: since 2026-12-23 the app icon is design/icon/variants.swift's v7c (DESIGN.md "App icon").
// Running this without --preview writes the old icon over the current one.
//
//   swift scripts/generate-app-icon.swift            write App/Assets.xcassets/AppIcon.appiconset
//   swift scripts/generate-app-icon.swift --preview  write a contact sheet to the path given next
//
// A dark rounded plate inset on Apple's macOS grid, a light outline
// shape and a green status dot. Here the shape is an envelope in the app's amber, and a terminal cursor sits
// in it. Every size is drawn natively; below 48 px strokes get heavier and the small details are dropped.
//
import Cocoa

enum Palette {
    // The app's Theme colors (App/Theme.swift).
    static let ink = CGColor(srgbRed: 0x0A / 255, green: 0x0B / 255, blue: 0x09 / 255, alpha: 1)
    static let inkLift = CGColor(srgbRed: 0x1E / 255, green: 0x1F / 255, blue: 0x1A / 255, alpha: 1)
    static let amber = CGColor(srgbRed: 0xFF / 255, green: 0xB5 / 255, blue: 0x47 / 255, alpha: 1)
    static let amberDim = CGColor(srgbRed: 0xFF / 255, green: 0xB5 / 255, blue: 0x47 / 255, alpha: 0.16)
    static let green = CGColor(srgbRed: 0x7C / 255, green: 0xFF / 255, blue: 0x9A / 255, alpha: 1)
    static let edge = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.07)
}

func draw(_ ctx: CGContext, size: CGFloat) {
    let tiny = size < 48
    // Apple's macOS grid: the plate is about 80% of the canvas; small sizes use more of it.
    let inset = size * (tiny ? 0.045 : 0.098)
    let side = size - inset * 2
    let plate = CGRect(x: inset, y: inset, width: side, height: side)
    let radius = side * 0.2237
    func f(_ v: CGFloat) -> CGFloat { inset + v * side }
    func w(_ v: CGFloat) -> CGFloat { max(v * side * (tiny ? 1.6 : 1), 1) }

    // Plate with a soft top light.
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [Palette.inkLift, Palette.ink] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    ctx.restoreGState()
    if !tiny {
        ctx.setStrokeColor(Palette.edge)
        ctx.setLineWidth(max(side * 0.006, 1))
        let r = plate.insetBy(dx: side * 0.003, dy: side * 0.003)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.strokePath()
    }

    // Envelope (CoreGraphics y runs upward).
    let env = CGRect(x: f(0.17), y: f(tiny ? 0.24 : 0.25), width: side * 0.66, height: side * (tiny ? 0.50 : 0.48))
    let envRadius = side * 0.06
    ctx.setFillColor(Palette.amberDim)
    ctx.addPath(CGPath(roundedRect: env, cornerWidth: envRadius, cornerHeight: envRadius, transform: nil))
    ctx.fillPath()
    ctx.setStrokeColor(Palette.amber)
    ctx.setLineWidth(w(0.045))
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.addPath(CGPath(roundedRect: env, cornerWidth: envRadius, cornerHeight: envRadius, transform: nil))
    ctx.strokePath()
    // Flap: a V from the top corners down to the middle.
    let lineInset = w(0.045) * 0.9
    ctx.move(to: CGPoint(x: env.minX + lineInset, y: env.maxY - lineInset))
    ctx.addLine(to: CGPoint(x: env.midX, y: env.minY + env.height * 0.40))
    ctx.addLine(to: CGPoint(x: env.maxX - lineInset, y: env.maxY - lineInset))
    ctx.strokePath()

    guard !tiny else { return }
    // Terminal cursor under the flap: the app is keyboard first.
    let cursor = CGRect(x: env.midX - side * 0.045, y: env.minY + env.height * 0.12, width: side * 0.09, height: side * 0.032)
    ctx.setFillColor(Palette.amber)
    ctx.fill(cursor)

    // Status dot, top right, with a ring of plate color so it reads as separate from the envelope.
    let dot = CGPoint(x: env.maxX - side * 0.02, y: env.maxY - side * 0.01)
    let r = side * 0.062
    ctx.setFillColor(Palette.ink)
    ctx.fillEllipse(in: CGRect(x: dot.x - r * 1.45, y: dot.y - r * 1.45, width: r * 2.9, height: r * 2.9))
    ctx.setFillColor(Palette.green)
    ctx.fillEllipse(in: CGRect(x: dot.x - r, y: dot.y - r, width: r * 2, height: r * 2))
}

func png(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    draw(ctx, size: CGFloat(size))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
    // Contact sheet: 1024, 256, 128, 64, 32, 16 on the app background.
    let sizes = [512, 256, 128, 64, 32, 16]
    let width = sizes.reduce(0) { $0 + $1 + 40 } + 40
    let ctx = CGContext(data: nil, width: width, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.93, blue: 0.92, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: 600))
    var x = 40
    for s in sizes {
        let img = NSBitmapImageRep(data: png(size: s))!.cgImage!
        ctx.draw(img, in: CGRect(x: x, y: 44, width: s, height: s))
        x += s + 40
    }
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: args[i + 1]))
    print("preview written")
} else {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for s in [16, 32, 64, 128, 256, 512, 1024] {
        try! png(size: s).write(to: dir.appendingPathComponent("icon_\(s).png"))
    }
    let entries: [(Int, Int, Int)] = [(16, 1, 16), (16, 2, 32), (32, 1, 32), (32, 2, 64), (128, 1, 128), (128, 2, 256),
                                      (256, 1, 256), (256, 2, 512), (512, 1, 512), (512, 2, 1024)]
    let images = entries.map { size, scale, file in
        "    { \"idiom\" : \"mac\", \"scale\" : \"\(scale)x\", \"size\" : \"\(size)x\(size)\", \"filename\" : \"icon_\(file).png\" }"
    }.joined(separator: ",\n")
    let contents = "{\n  \"images\" : [\n\(images)\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
    try! contents.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    let catalog = dir.deletingLastPathComponent().appendingPathComponent("Contents.json")
    try! "{\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n".write(to: catalog, atomically: true, encoding: .utf8)
    print("wrote \(dir.path)")
}
