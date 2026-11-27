// README pictures: the arrow cursor drawn over test backgrounds with the same per-pixel formulas
// the app's filters use (main.swift, makeFilter). Rendered, not screenshots: the real overlay is
// composited by the window server.   swiftc -O tools/readme/shots.swift -o .build/shots && .build/shots docs/readme
import AppKit

_ = NSApplication.shared  // without it NSCursor.arrow.image has size 0
typealias RGB = (Double, Double, Double)
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs/readme"

func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
func snap(_ v: Double) -> Double { clamp(0.5 + 20 * (0.46 - v)) }
let modes: [(String, (RGB) -> RGB)] = [
    ("Pure invert (Windows): 255 − c. Mid-grey maps to itself", { (1 - $0.0, 1 - $0.1, 1 - $0.2) }),
    ("Threshold invert (default): every channel snaps to the far end", { (snap($0.0), snap($0.1), snap($0.2)) }),
    ("Black & white: snaps on brightness", { let l = snap(0.2126 * $0.0 + 0.7152 * $0.1 + 0.0722 * $0.2); return (l, l, l) }),
]

func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGB {
    let c = (1 - abs(2 * l - 1)) * s, x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1)), m = l - c / 2
    let (r, g, b): RGB = [(c, x, 0), (x, c, 0), (0, c, x), (0, x, c), (x, 0, c), (c, 0, x)][min(5, Int(h * 6))]
    return (r + m, g + m, b + m)
}

/// Solid pixels of the system arrow, `scale` pixels per point.
func arrow(scale: Int) -> (w: Int, h: Int, solid: [Bool]) {
    let img = NSCursor.arrow.image, w = Int(img.size.width) * scale, h = Int(img.size.height) * scale
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    return (w, h, (0..<w * h).map { px[$0 * 4 + 3] > 127 })
}

/// One picture: `background` everywhere, `mode` applied inside each arrow; text drawn last.
func render(_ name: String, w: Int, h: Int, arrows: [(x: Int, y: Int)], scale: Int,
            background: (Int, Int) -> RGB, mode: (Int) -> ((RGB) -> RGB), labels: [(String, Int)] = []) {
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
            if x >= 0, y >= 0, x < w, y < h { put(x, y, mode(y)(background(x, y))) }
        } }
    }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (text, top) in labels {
        (text as NSString).draw(at: NSPoint(x: 24, y: h - top - 34), withAttributes: [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor(white: 0.92, alpha: 1)])
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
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
print("Wrote \(outDir)/hero.png, modes.png")
