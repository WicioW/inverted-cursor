// The app icon: a light and a dark half with a computer mouse across the border, inverted on each
// side (the menu bar icon in App.menuBarIcon is the same picture in one color). Writes a 1024 px PNG; tools/make-icon.sh turns it
// into assets/AppIcon.icns.   usage: icon <out.png>
import AppKit

let S: CGFloat = 1024
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let light = CGColor(gray: 0.96, alpha: 1), dark = CGColor(gray: 0.08, alpha: 1)

// macOS icon grid: an 824 px rounded square centered in 1024.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.clip()
func halves(_ left: CGColor, _ right: CGColor) {
    ctx.setFillColor(left); ctx.fill(CGRect(x: 0, y: 0, width: S / 2, height: S))
    ctx.setFillColor(right); ctx.fill(CGRect(x: S / 2, y: 0, width: S / 2, height: S))
}
halves(light, dark)

// The mouse and its wheel, each in the opposite color of what is behind it.
let body = CGPath(roundedRect: CGRect(x: 352, y: 252, width: 320, height: 520), cornerWidth: 160, cornerHeight: 160, transform: nil)
let wheel = CGPath(roundedRect: CGRect(x: 484, y: 590, width: 56, height: 120), cornerWidth: 28, cornerHeight: 28, transform: nil)
for (x, mouse, ground) in [(CGFloat(0), dark, light), (S / 2, light, dark)] {
    ctx.saveGState()
    ctx.clip(to: CGRect(x: x, y: 0, width: S / 2, height: S))
    ctx.setFillColor(mouse); ctx.addPath(body); ctx.fillPath()
    ctx.setFillColor(ground); ctx.addPath(wheel); ctx.fillPath()
    ctx.restoreGState()
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
