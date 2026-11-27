// The picture behind the DMG window (tools/make-dmg.sh): a light and a dark half with the arrow
// across the border, inverted on each side, and how to open the app the first time (it is not
// notarized). Writes background.png and background@2x.png into the folder given as argument.
// The window is 640 × 400; icon centers must match make-dmg.sh. Coordinates here are top-left, like Finder's.
import AppKit

_ = NSApplication.shared  // without it NSCursor.arrow.image has size 0
let W: CGFloat = 640, H: CGFloat = 400, split: CGFloat = 320, top: CGFloat = 236   // top: height of the icon area
let app = CGPoint(x: 150, y: 150), applications = CGPoint(x: 490, y: 150), icon: CGFloat = 96
let light = CGColor(gray: 0.95, alpha: 1), dark = CGColor(gray: 0.08, alpha: 1), panel = CGColor(gray: 0.13, alpha: 1)

/// White where the system arrow is solid, black elsewhere (a luminance mask for `clip(to:mask:)`).
func arrowMask(scale: Int) -> CGImage {
    let img = NSCursor.arrow.image, w = Int(img.size.width) * scale, h = Int(img.size.height) * scale
    let rgba = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: rgba, flipped: false)
    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    let src = rgba.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    let gray = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    let dst = gray.data!.bindMemory(to: UInt8.self, capacity: w * h)
    for i in 0..<w * h { dst[i] = src[i * 4 + 3] > 127 ? 255 : 0 }
    // While InvertedCursor runs, the system arrow is its transparent replacement.
    guard (0..<w * h).contains(where: { dst[$0] == 255 }) else { print("The system arrow is blank: quit InvertedCursor first"); exit(1) }
    return gray.makeImage()!
}

func render(scale: CGFloat, to path: String) {
    let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    /// Rect given from the top-left corner.
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: H - y - h, width: w, height: h) }
    func fill(_ r: CGRect, _ c: CGColor) { ctx.setFillColor(c); ctx.fill(r) }
    fill(rect(0, 0, split, top), light); fill(rect(split, 0, W - split, top), dark); fill(rect(0, top, W, H - top), panel)

    // Dotted path from the app to Applications, in each half's opposite color.
    for (from, to, color) in [(app.x + icon / 2 + 12, split, dark), (split, applications.x - icon / 2 - 12, light)] {
        ctx.setStrokeColor(color.copy(alpha: 0.45)!); ctx.setLineWidth(2); ctx.setLineCap(.round); ctx.setLineDash(phase: 0, lengths: [0.1, 8])
        ctx.move(to: CGPoint(x: from, y: H - app.y)); ctx.addLine(to: CGPoint(x: to, y: H - app.y)); ctx.strokePath()
    }

    // The arrow across the border: the halves swapped inside its silhouette. It fills only the
    // top-left of its 28 × 40 pt image, about 4…15 × 4…21 pt, so the image is shifted to center it.
    let s: CGFloat = 5, box = rect(split - 9.5 * s, app.y - 12.5 * s, 28 * s, 40 * s)
    ctx.saveGState()
    ctx.clip(to: box, mask: arrowMask(scale: 10))
    fill(rect(0, 0, split, top), dark); fill(rect(split, 0, W - split, top), light)
    ctx.restoreGState()

    // Finder writes the icon names in black on a background picture, also in dark mode: a light
    // plate under the name on the dark half (65 pt under the icon center).
    ctx.addPath(CGPath(roundedRect: rect(applications.x - 62, applications.y + 54, 124, 22), cornerWidth: 6, cornerHeight: 6, transform: nil))
    ctx.setFillColor(light); ctx.fillPath()

    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    func text(_ t: String, _ y: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, gray: CGFloat = 0.9) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        (t as NSString).draw(at: NSPoint(x: 60, y: H - y - font.ascender + font.descender), withAttributes: [
            .font: font, .foregroundColor: NSColor(white: gray, alpha: 1)])
    }
    text("First launch", 254, size: 14, weight: .semibold)
    for (n, line) in ["1.  Drag InvertedCursor to Applications and open it.",
                      "2.  macOS says it can't verify the app: click Done.",
                      "3.  System Settings → Privacy & Security → scroll to the bottom → Open Anyway."].enumerated() {
        text(line, 278 + CGFloat(n) * 24, size: 13)
    }
    text("InvertedCursor isn't notarized by Apple. Its code is open: github.com/WicioW/inverted-cursor", 356, size: 11, gray: 0.6)

    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
render(scale: 1, to: "\(folder)/background.png")
render(scale: 2, to: "\(folder)/background@2x.png")
