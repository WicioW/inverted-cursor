// README pictures: the arrow cursor drawn over test backgrounds with the same per-pixel formulas
// the app's filters use (main.swift, makeFilter). Rendered, not screenshots: the real overlay is
// composited by the window server.   swiftc -O tools/readme/shots.swift -o .build/shots && .build/shots docs/readme
// Quit InvertedCursor first: while it runs, the system arrow is its transparent replacement.
import AppKit

_ = NSApplication.shared  // without it NSCursor.arrow.image has size 0
typealias RGB = (Double, Double, Double)
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs/readme"

func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
func snap(_ v: Double) -> Double { clamp(0.5 + 20 * (0.46 - v)) }
func luma(_ c: RGB) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
/// The white parts of the cursor: black or white, whichever is nearer to the background.
func edge(_ c: RGB) -> RGB { let l = 1 - snap(luma(c)); return (l, l, l) }
/// A mode gives the color of one cursor pixel: `ink` is the arrow's dark body, the rest its white edge.
typealias Mode = (RGB, _ ink: Bool) -> RGB
let modes: [(String, Mode)] = [
    ("Pure invert (Windows): 255 − c. Mid-grey maps to itself", { c, ink in ink ? (1 - c.0, 1 - c.1, 1 - c.2) : c }),
    ("Threshold invert (default): every channel snaps to the far end", { c, ink in ink ? (snap(c.0), snap(c.1), snap(c.2)) : edge(c) }),
    ("Black & white: snaps on brightness", { c, ink in let l = snap(luma(c)); return ink ? (l, l, l) : edge(c) }),
]

func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGB {
    let c = (1 - abs(2 * l - 1)) * s, x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1)), m = l - c / 2
    let (r, g, b): RGB = [(c, x, 0), (x, c, 0), (0, c, x), (0, x, c), (x, 0, c), (c, 0, x)][min(5, Int(h * 6))]
    return (r + m, g + m, b + m)
}

/// The system arrow, `scale` pixels per point, split as in the app (main.swift, Shape.of):
/// solid pixels, and of those the ink (dark ones).
func arrow(scale: Int) -> (w: Int, h: Int, solid: [Bool], ink: [Bool]) {
    let img = NSCursor.arrow.image, w = Int(img.size.width) * scale, h = Int(img.size.height) * scale
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    let solid = (0..<w * h).map { px[$0 * 4 + 3] > 127 }
    guard solid.contains(true) else { print("The system arrow is blank: quit InvertedCursor first"); exit(1) }
    let ink = (0..<w * h).map { i -> Bool in
        let a = Double(px[i * 4 + 3])
        return a > 215 && 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2]) < 0.85 * a
    }
    return (w, h, solid, ink)
}

/// One picture: `background` everywhere, `mode` applied inside each arrow; text drawn last.
func picture(w: Int, h: Int, arrows: [(x: Int, y: Int)], scale: Int,
             background: (Int, Int) -> RGB, mode: (Int) -> Mode, labels: [(String, Int)] = []) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    func put(_ x: Int, _ y: Int, _ c: RGB) {
        let i = (y * w + x) * 4
        px[i] = UInt8(clamp(c.0) * 255); px[i + 1] = UInt8(clamp(c.1) * 255); px[i + 2] = UInt8(clamp(c.2) * 255); px[i + 3] = 255
    }
    for y in 0..<h { for x in 0..<w { put(x, y, background(x, y)) } }
    let a = arrow(scale: scale)
    for p in arrows {
        for ay in 0..<a.h { for ax in 0..<a.w where a.solid[ay * a.w + ax] {
            let x = p.x + ax, y = p.y + ay
            if x >= 0, y >= 0, x < w, y < h { put(x, y, mode(y)(background(x, y), a.ink[ay * a.w + ax])) }
        } }
    }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (text, top) in labels {
        (text as NSString).draw(at: NSPoint(x: 24, y: h - top - 34), withAttributes: [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor(white: 0.92, alpha: 1)])
    }
    return ctx.makeImage()!
}
func render(_ name: String, w: Int, h: Int, arrows: [(x: Int, y: Int)], scale: Int,
            background: (Int, Int) -> RGB, mode: (Int) -> Mode, labels: [(String, Int)] = []) {
    let rep = NSBitmapImageRep(cgImage: picture(w: w, h: h, arrows: arrows, scale: scale, background: background, mode: mode, labels: labels))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}

// The arrow fills only the top-left of its 28 × 40 pt image (the rest is room for the shadow),
// about 4 pt in from the corner: positions below are for the image, hence the offsets.
// hero: hue across, light to dark down; the default mode.
do {
    let w = 1600, h = 600, s = 7
    render("hero", w: w, h: h, arrows: (0..<3).flatMap { r in (0..<8).map { c in (x: 50 + c * 195, y: 12 + r * 195) } }, scale: s,
           background: { x, y in hsl(Double(x) / Double(w), 0.75, 0.88 - 0.76 * Double(y) / Double(h)) },
           mode: { _ in modes[1].1 })
}
// modes: per mode a label bar, then a grey ramp and a hue sweep, a row of arrows on each.
do {
    let w = 1600, bar = 52, band = 130, row = bar + 2 * band, s = 6
    render("modes", w: w, h: row * modes.count,
           arrows: modes.indices.flatMap { m in (0..<2).flatMap { b in (0..<11).map { c in (x: 30 + c * 142, y: m * row + bar + b * band - 10) } } },
           scale: s,
           background: { x, y in
               let t = Double(x) / Double(w - 1), yy = y % row
               if yy < bar { return (0.11, 0.11, 0.12) }
               return yy < bar + band ? (t, t, t) : hsl(t, 0.8, 0.5)
           },
           mode: { y in modes[min(modes.count - 1, y / row)].1 },
           labels: modes.enumerated().map { ($1.0, $0 * row + 10) })
}
// demo.gif: the arrow crosses blocks of flat colors (a GIF has 256 colors, a gradient would band)
// on a wave, so it also straddles the border between the rows. A loop: out on the right, in on the left.
do {
    let w = 800, h = 240, block = 100, frames = 120
    let top: [RGB] = [(1, 1, 1), hsl(0.13, 0.9, 0.6), hsl(0.55, 0.8, 0.75), (0.5, 0.5, 0.5),
                      hsl(0, 0.8, 0.55), hsl(0.33, 0.7, 0.45), hsl(0.62, 0.8, 0.5), (0, 0, 0)]
    let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(outDir)/demo.gif") as CFURL, "com.compuserve.gif" as CFString, frames, nil)!
    CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for f in 0..<frames {
        let t = Double(f) / Double(frames)
        let frame = picture(w: w, h: h, arrows: [(x: Int(-90 + t * Double(w + 90)), y: Int(60 + 70 * sin(t * 4 * .pi)))], scale: 5,
                            background: { x, y in top[y < h / 2 ? x / block : 7 - x / block] }, mode: { _ in modes[1].1 })
        CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.04]] as CFDictionary)
    }
    CGImageDestinationFinalize(gif)
}
// social.png: the picture shown when the repo or the site is linked (GitHub: Settings → Social
// preview; the site's og:image). 1280 × 640: a color field with arrows, the name on a dark band.
do {
    let w = 1280, h = 640, field = 430
    let base = picture(w: w, h: h, arrows: (0..<2).flatMap { r in (0..<6).map { c in (x: 70 + c * 205, y: 8 + r * 205) } }, scale: 7,
                       background: { x, y in y < field ? hsl(Double(x) / Double(w), 0.75, 0.86 - 0.72 * Double(y) / Double(field)) : (0.07, 0.07, 0.08) },
                       mode: { _ in modes[1].1 })
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (text, size, weight, gray, y) in [("InvertedCursor", 64.0, NSFont.Weight.semibold, 1.0, 96.0),
                                          ("The Windows inverted mouse pointer, on macOS", 34.0, NSFont.Weight.regular, 0.7, 40.0)] {
        (text as NSString).draw(at: NSPoint(x: 64, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(white: gray, alpha: 1)])
    }
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/social.png"))
}
print("Wrote \(outDir)/hero.png, modes.png, demo.gif, social.png")
