// InvertedCursor — prototype: Windows-style inverted pointer on macOS.
// Two independent parts:
//   1. Overlay: a WindowServer-aware CABackdropLayer with an invert filter, masked to the
//      cursor's silhouette, moved to the pointer every frame (technique: cursor-fatuus).
//   2. Hider: registers a transparent cursor with SkyLight and re-applies it whenever the
//      window server changes the cursor (technique: MacCursor / Cursorlight).
// Everything here is private API. Build: tools/make-app.sh
import AppKit

// MARK: - Cursor silhouette

struct Shape {
    let mask: CGImage      // white where the cursor is solid, clear elsewhere
    let ring: CGImage      // white in a thin band just outside the silhouette
    let size: CGSize       // points, including `pad` on every side
    let hotSpot: CGPoint   // points, from top-left of the padded image

    static let pad = 2          // points of room around the cursor for the outline
    static let outline = 1.5    // outline thickness in points

    /// nil when the cursor has no solid pixels (i.e. it is our own blank cursor).
    static func of(_ c: NSCursor) -> Shape? {
        let scale = 2, p = pad * scale
        let iw = Int(c.image.size.width) * scale, ih = Int(c.image.size.height) * scale
        let w = iw + 2 * p, h = ih + 2 * p
        func context() -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard iw > 0, ih > 0, let ctx = context(), let ringCtx = context(),
              let data = ctx.data, let ringData = ringCtx.data else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        c.image.draw(in: NSRect(x: p, y: p, width: iw, height: ih))
        NSGraphicsContext.restoreGraphicsState()
        // Threshold alpha so the cursor's soft drop shadow doesn't become a ghost.
        let px = data.bindMemory(to: UInt32.self, capacity: w * h)
        var solid = [Bool](repeating: false, count: w * h), count = 0
        for i in 0..<(w * h) {
            solid[i] = (px[i] >> 24) > 127
            px[i] = solid[i] ? 0xFFFF_FFFF : 0
            if solid[i] { count += 1 }
        }
        guard count > 0 else { return nil }
        // Ring = pixels outside the silhouette within `outline` of it (brute-force dilation;
        // cursors are tiny, so this is a few hundred thousand checks at most).
        let r = Int((outline * Double(scale)).rounded(.up)), r2 = outline * Double(scale) * outline * Double(scale)
        let ringPx = ringData.bindMemory(to: UInt32.self, capacity: w * h)
        for y in 0..<h {
            for x in 0..<w where !solid[y * w + x] {
                var near = false
                search: for dy in -r...r {
                    for dx in -r...r where Double(dx * dx + dy * dy) <= r2 {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, ny >= 0, nx < w, ny < h, solid[ny * w + nx] { near = true; break search }
                    }
                }
                ringPx[y * w + x] = near ? 0xFFFF_FFFF : 0
            }
        }
        guard let mask = ctx.makeImage(), let ring = ringCtx.makeImage() else { return nil }
        return Shape(mask: mask, ring: ring,
                     size: CGSize(width: w / scale, height: h / scale),
                     hotSpot: CGPoint(x: c.hotSpot.x + CGFloat(pad), y: c.hotSpot.y + CGFloat(pad)))
    }
}

// MARK: - Overlay

enum FilterMode: String, CaseIterable {
    case step = "Threshold Invert (visible on grey)"
    case blackWhite = "Black & White (highest contrast)"
    case invert = "Pure Invert (like Windows)"
    case outlined = "Pure Invert + Outline"
}

/// Plain inversion maps mid-grey to itself. These matrices snap each output to 0 or 1
/// around a threshold instead. 0.46 (sRGB) is where black and white contrast equally
/// against the background (~4.6:1), so the worst case is still readable.
private let threshold: Float = 0.46
private let gain: Float = 20  // steepness of the snap; lower = softer transition

func makeFilter(_ mode: FilterMode) -> NSObject? {
    guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
    let make = NSSelectorFromString("filterWithType:")
    switch mode {
    case .invert, .outlined:
        return cls.perform(make, with: "colorInvert")?.takeUnretainedValue() as? NSObject
    case .step, .blackWhite:
        // out = clamp(0.5 + gain * (threshold - x)); x is the channel itself (.step, keeps
        // the complementary hue) or the luma (.blackWhite). The constant sits in the alpha
        // column so transparent pixels stay transparent.
        let k = gain, bias = gain * threshold + 0.5
        let w: [Float] = [0.2126, 0.7152, 0.0722]
        var m = [Float](repeating: 0, count: 20)
        for row in 0..<3 {
            for col in 0..<3 {
                m[row * 5 + col] = mode == .step ? (row == col ? -k : 0) : -k * w[col]
            }
            m[row * 5 + 3] = bias
        }
        m[18] = 1  // alpha' = alpha
        let f = cls.perform(make, with: "colorMatrix")?.takeUnretainedValue() as? NSObject
        f?.setValue(NSValue(bytes: &m, objCType: "{CAColorMatrix=ffffffffffffffffffff}"),
                    forKey: "inputColorMatrix")
        return f
    }
}

final class OverlayWindow: NSWindow {
    let holder = CALayer()           // moved to the pointer each frame
    private let fill: CALayer        // inverts what is under the silhouette
    private let ring: CALayer        // black/white outline; never overlaps `fill`
    private let fillMask = CALayer(), ringMask = CALayer()

    init?(screen: NSScreen) {
        guard let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return nil }
        fill = cls.init(); ring = cls.init()
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        holder.anchorPoint = .zero
        for (layer, mask) in [(ring, ringMask), (fill, fillMask)] {
            layer.setValue(true, forKey: "windowServerAware")  // else it only sees our own window
            layer.mask = mask
            holder.addSublayer(layer)
        }
        ring.filters = makeFilter(.blackWhite).map { [$0] }
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(holder)
        contentView = view
    }

    func configure(shape: Shape, filter: FilterMode) {
        let bounds = CGRect(origin: .zero, size: shape.size)
        holder.bounds = bounds
        for l in [fill, ring, fillMask, ringMask] { l.frame = bounds }
        fillMask.contents = shape.mask
        ringMask.contents = shape.ring
        fill.filters = makeFilter(filter).map { [$0] }
        ring.isHidden = filter != .outlined
    }
}

// MARK: - Hiding the system cursor (SkyLight)

final class Hider {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias RegisterFn = @convention(c) (
        Int32, UnsafePointer<CChar>, Bool, Bool, UInt, CFArray, CGSize, CGPoint,
        UnsafeMutablePointer<Int>, CGRect, CGFloat, Int) -> Int32
    private typealias SetRegisteredFn =
        @convention(c) (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<Int>) -> Int32
    private typealias RemoveFn = @convention(c) (Int32, UnsafePointer<CChar>, Bool) -> Int32
    private typealias SeedFn = @convention(c) () -> Int32
    private typealias SetSystemFn = @convention(c) (Int32, Int32) -> Int32
    private typealias DockFn = @convention(c) (Int32, Bool) -> Int32
    private typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let name = "local.invertedcursor.blank"
    private let conn: ConnFn, register: RegisterFn, setRegistered: SetRegisteredFn
    private let seedFn: SeedFn, setSystem: SetSystemFn
    private let remove: RemoveFn?, dock: DockFn?, setProperty: SetPropFn?

    private let lock = NSLock()
    private var running = false
    private var lastSeed: Int32 = 0
    private var quiet = 0
    /// Called on the main thread when another app changed the cursor, before we blank it again.
    var onForeignCursor: (() -> Void)?

    var seed: Int32 { seedFn() }
    var isHidden: Bool { lock.lock(); defer { lock.unlock() }; return running }

    init?() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        else { return nil }
        func load<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let c = load("SLSMainConnectionID", ConnFn.self),
              let r = load("SLSRegisterCursorWithImages", RegisterFn.self),
              let s = load("SLSSetRegisteredCursor", SetRegisteredFn.self),
              let seed = load("SLSCurrentCursorSeed", SeedFn.self),
              let sys = load("SLSSetSystemDefinedCursor", SetSystemFn.self) else { return nil }
        conn = c; register = r; setRegistered = s; seedFn = seed; setSystem = sys
        remove = load("SLSRemoveRegisteredCursor", RemoveFn.self)
        dock = load("SLSSetDockCursorOverride", DockFn.self)
        setProperty = load("SLSSetConnectionProperty", SetPropFn.self)
    }

    /// Returns false when the window server refused the blank cursor.
    @discardableResult func hide() -> Bool {
        guard !isHidden else { return true }
        let size = CGSize(width: 16, height: 16)
        guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let blank = ctx.makeImage() else { return false }
        // Without this the window server ignores cursor changes from a non-frontmost app.
        _ = setProperty?(conn(), conn(), "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        var s = 0
        let err = Self.name.withCString {
            register(conn(), $0, true, true, 1, [blank] as CFArray, size, .zero, &s,
                     CGRect(origin: .zero, size: size), 0, 0)
        }
        guard err == 0 else { print("register blank cursor failed: \(err)"); return false }
        _ = dock?(conn(), true)  // keep it hidden over the Dock too
        lock.lock(); running = true; lock.unlock()
        apply()
        let t = Thread { [self] in watch() }
        t.qualityOfService = .userInteractive
        t.start()
        return true
    }

    func show() {
        lock.lock(); let was = running; running = false; lock.unlock()
        guard was else { return }
        _ = dock?(conn(), false)
        _ = Self.name.withCString { remove?(conn(), $0, true) }
        _ = setSystem(conn(), 0)  // back to the arrow
    }

    /// The pointer moved: poll fast for a while (cursor changes follow movement).
    func nudge() { lock.lock(); quiet = 0; lock.unlock() }

    private func apply() {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        var s = 0
        _ = Self.name.withCString { setRegistered(conn(), $0, &s) }
        lastSeed = seedFn()
    }

    /// The window server resets the cursor as the pointer crosses windows; put ours back.
    private func watch() {
        while true {
            lock.lock()
            let alive = running, changed = seedFn() != lastSeed
            if !changed { quiet = min(quiet + 1, 601) }
            let idle = quiet > 600
            lock.unlock()
            guard alive else { return }
            if changed {
                // Let the overlay read the cursor the app wanted, then blank it again.
                DispatchQueue.main.sync { self.onForeignCursor?() }
                apply()
                nudge()
            }
            usleep(idle ? 16_000 : 400)
        }
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate {
    private var windows: [OverlayWindow] = []
    private var link: CADisplayLink?
    private var lastMouse: CGPoint?
    private var lastSeed: Int32 = 0
    private var shape = Shape.of(.arrow)!
    private let hider = Hider()
    private var filterMode = ProcessInfo.processInfo.environment["IC_FILTER"]
        .flatMap { name in FilterMode.allCases.first { "\($0)" == name } } ?? .step
    /// IC_OFFSET=n draws the overlay n points right of the pointer (debug: compare with
    /// the real cursor when running with IC_NOHIDE=1).
    private let debugOffset = ProcessInfo.processInfo.environment["IC_OFFSET"].flatMap(Double.init) ?? 0
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    func applicationDidFinishLaunching(_ note: Notification) {
        if let s = Shape.of(NSCursor.currentSystem ?? .arrow) { shape = s }
        hider?.onForeignCursor = { [weak self] in self?.readCursor() }
        rebuild()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
        if ProcessInfo.processInfo.environment["IC_NOHIDE"] == nil { setHidden(true) }
        buildMenu()
    }

    func applicationWillTerminate(_ note: Notification) { hider?.show() }

    private func setHidden(_ on: Bool) {
        guard let hider else { print("SkyLight symbols missing: system cursor stays visible"); return }
        if on {
            let ok = hider.hide()
            // Self-check: once blanked, the current system cursor should have no solid pixels.
            let blank = NSCursor.currentSystem.map { Shape.of($0) == nil }
            print("hide system cursor: registered=\(ok) currentSystemIsBlank=\(blank.map(String.init) ?? "unknown")")
        } else {
            hider.show()
        }
    }

    /// Another app set a cursor (arrow, I-beam, hand…): adopt its silhouette.
    private func readCursor() {
        guard let s = NSCursor.currentSystem.flatMap(Shape.of) else { return }
        shape = s
        configureAll()
        lastMouse = nil  // hot spot may have changed
    }

    private func configureAll() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        windows.forEach { $0.configure(shape: shape, filter: filterMode) }
        CATransaction.commit()
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.compactMap(OverlayWindow.init)
        if windows.isEmpty { print("CABackdropLayer unavailable: nothing to draw") }
        configureAll()
        windows.forEach { $0.orderFrontRegardless() }
        lastMouse = nil
        link?.invalidate()
        link = NSScreen.screens.first?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ l: CADisplayLink) {
        // Without the hider nobody tells us about cursor changes: watch the seed here.
        if let hider, !hider.isHidden, hider.seed != lastSeed { lastSeed = hider.seed; readCursor() }
        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse
        hider?.nudge()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for w in windows {
            w.holder.position = CGPoint(
                x: mouse.x - w.frame.minX - shape.hotSpot.x + debugOffset,
                y: mouse.y - w.frame.minY - (shape.size.height - shape.hotSpot.y))
        }
        CATransaction.commit()
    }

    // MARK: Menu (variants to compare by eye)

    private func buildMenu() {
        status.button?.title = "⬉"
        let menu = NSMenu()
        func item(_ title: String, _ sel: Selector, on: Bool, tag: Int = 0) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.tag = tag
            menu.addItem(i)
        }
        item("Hide System Cursor",#selector(toggleHide), on: hider?.isHidden ?? false)
        menu.addItem(.separator())
        for (n, mode) in FilterMode.allCases.enumerated() {
            item(mode.rawValue, #selector(pickFilter), on: filterMode == mode, tag: n)
        }
        menu.addItem(.separator())
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            menu.addItem(NSMenuItem(title: "InvertedCursor \(v)", action: nil, keyEquivalent: ""))  // no action: greyed out
        }
        item("Quit", #selector(quit), on: false)
        status.menu = menu
    }

    @objc private func toggleHide() { setHidden(!(hider?.isHidden ?? false)); buildMenu() }
    @objc private func pickFilter(_ sender: NSMenuItem) {
        filterMode = FilterMode.allCases[sender.tag]; configureAll(); buildMenu()
    }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
// Ctrl+C / kill must give the real cursor back.
signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
let signals = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { delegate.quit() }
    s.resume()
    return s
}
// IC_SECONDS=n quits after n seconds (used for unattended self-checks).
if let n = ProcessInfo.processInfo.environment["IC_SECONDS"].flatMap(Double.init) {
    DispatchQueue.main.asyncAfter(deadline: .now() + n) { delegate.quit() }
}
app.run()
