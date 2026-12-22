// InvertedCursor — prototype: Windows-style inverted pointer on macOS.
// Two independent parts:
//   1. Overlay: a WindowServer-aware CABackdropLayer with an invert filter, masked to the
//      cursor's silhouette, moved to the pointer every frame (technique: cursor-fatuus).
//   2. Hider: registers a transparent cursor with SkyLight and re-applies it whenever the
//      window server changes the cursor (technique: MacCursor / Cursorlight).
// Everything here is private API. Build: tools/make-app.sh
import AppKit
import CryptoKit
import ServiceManagement

// MARK: - Cursor silhouette

struct Shape {
    let mask: CGImage      // white on the cursor's ink: its dark pixels
    let ring: CGImage      // white on the rest of the cursor: the white edge and the white insides
    let size: CGSize       // points
    let hotSpot: CGPoint   // points, from top-left

    /// nil when the cursor has no solid pixels (i.e. it is our own blank cursor).
    static func of(_ c: NSCursor) -> Shape? {
        let scale = 2
        let w = Int(c.image.size.width) * scale, h = Int(c.image.size.height) * scale
        func context() -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard w > 0, h > 0, let ctx = context(), let ringCtx = context(),
              let data = ctx.data, let ringData = ringCtx.data else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        c.image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        let px = data.bindMemory(to: UInt32.self, capacity: w * h)
        let ringPx = ringData.bindMemory(to: UInt32.self, capacity: w * h)
        var count = 0, inked = 0
        for i in 0..<(w * h) {
            let v = px[i], a = Double(v >> 24)
            // Threshold alpha so the cursor's soft drop shadow doesn't become a ghost.
            let solid = a > 127
            // Ink = dark (brightness without the premultiply). The alpha limit keeps the white
            // edge's soft rim out: over the shadow it is grey, and would leave ink specks.
            let luma = 0.2126 * Double(v & 0xFF) + 0.7152 * Double((v >> 8) & 0xFF) + 0.0722 * Double((v >> 16) & 0xFF)
            let ink = a > 215 && luma < 0.85 * a
            px[i] = ink ? 0xFFFF_FFFF : 0
            ringPx[i] = solid && !ink ? 0xFFFF_FFFF : 0
            if solid { count += 1 }
            if ink { inked += 1 }
        }
        // An app's own cursor can be all white (video editors on a dark window). With no ink it
        // would be only an edge in the background's own tone, or nothing in Pure Invert:
        // make the whole shape ink then.
        if inked * 10 < count { for i in 0..<(w * h) { px[i] |= ringPx[i]; ringPx[i] = 0 } }
        guard count > 0, let mask = ctx.makeImage(), let ring = ringCtx.makeImage() else { return nil }
        return Shape(mask: mask, ring: ring, size: CGSize(width: w / scale, height: h / scale), hotSpot: c.hotSpot)
    }
}

// MARK: - Overlay

enum FilterMode: String, CaseIterable {
    case step = "Threshold Invert (visible on grey)"
    case blackWhite = "Black & White (highest contrast)"
    case invert = "Pure Invert (like Windows)"   // ink only, no edge: it vanishes on mid-grey
    case outlined = "Pure Invert + Outline"
}

/// Plain inversion maps mid-grey to itself. These matrices snap each output to 0 or 1
/// around a threshold instead. 0.46 (sRGB) is where black and white contrast equally
/// against the background (~4.6:1), so the worst case is still readable.
private let threshold: Float = 0.46
private let gain: Float = 20  // steepness of the snap; lower = softer transition

/// `edge`: the tone for the cursor's white parts, black or white, whichever is nearer to the
/// background: the opposite of what the ink becomes, as in the system cursor.
func makeFilter(_ mode: FilterMode, edge: Bool = false) -> NSObject? {
    guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
    let make = NSSelectorFromString("filterWithType:")
    switch mode {
    case .invert, .outlined:
        return cls.perform(make, with: "colorInvert")?.takeUnretainedValue() as? NSObject
    case .step, .blackWhite:
        // out = clamp(0.5 + gain * (threshold - x)); x is the channel itself (.step, keeps
        // the complementary hue) or the luma (.blackWhite). The constant sits in the alpha
        // column so transparent pixels stay transparent.
        let k = edge ? -gain : gain, bias = k * threshold + 0.5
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

/// Every pixel becomes `rgb` (0xRRGGBB): the color sits in the alpha column, as the bias above.
func makeColorFilter(_ rgb: Int) -> NSObject? {
    guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
    var m = [Float](repeating: 0, count: 20)
    for (row, shift) in [16, 8, 0].enumerated() { m[row * 5 + 3] = Float((rgb >> shift) & 0xFF) / 255 }
    m[18] = 1  // alpha' = alpha
    let f = cls.perform(NSSelectorFromString("filterWithType:"), with: "colorMatrix")?.takeUnretainedValue() as? NSObject
    f?.setValue(NSValue(bytes: &m, objCType: "{CAColorMatrix=ffffffffffffffffffff}"), forKey: "inputColorMatrix")
    return f
}

final class OverlayWindow: NSWindow {
    let holder = CALayer()           // moved to the pointer each frame
    private let fill: CALayer        // inverts what is under the silhouette
    private let ring: CALayer        // the cursor's white parts, black or white; never overlaps `fill`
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
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(holder)
        contentView = view
    }

    /// `color`: Fixed Color (0xRRGGBB) instead of `filter`.
    func configure(shape: Shape, filter: FilterMode, color: Int?) {
        let bounds = CGRect(origin: .zero, size: shape.size)
        holder.bounds = bounds
        for l in [fill, ring, fillMask, ringMask] { l.frame = bounds }
        fillMask.contents = shape.mask
        ringMask.contents = shape.ring
        fill.filters = (color.map(makeColorFilter) ?? makeFilter(filter)).map { [$0] }
        // The white parts: opposite to the inverted ink, so the tone near the background. A fixed
        // color does not follow the background, so there they take the far tone: the pointer
        // shows even on its own color.
        ring.filters = makeFilter(.blackWhite, edge: color == nil).map { [$0] }
        ring.isHidden = color == nil && filter == .invert
    }
}

// MARK: - Hiding the system cursor (SkyLight)

/// Two layers. The system's own cursors (arrow, I-beam, hand, resize…) get their images replaced
/// by transparent ones, so an app that sets one of them shows nothing, with no gap. Any other
/// cursor (an app's own image, an animated one) is caught after the fact: the watcher sees the
/// cursor seed change and sets a blank cursor, which can leave the real one visible for a frame.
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
    private typealias CopyFn = @convention(c) (
        Int32, UnsafePointer<CChar>, UnsafeMutablePointer<CGSize>, UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<UInt>, UnsafeMutablePointer<CGFloat>, UnsafeMutablePointer<Unmanaged<CFArray>?>) -> Int32

    private struct Original { let name: String, size: CGSize, hotSpot: CGPoint, images: CFArray }
    /// A replaced system cursor is a transparent image of this size whose hot spot x is its key
    /// in `swapped`: that is how the watcher tells which cursor an app asked for.
    private static let swapSize = CGSize(width: 64, height: 64)
    /// The originals are also registered under this prefix, so a run after a crash can still
    /// put them back (the window server keeps both until logout).
    private static let backup = "local.invertedcursor.original."
    private var swapped: [Int: (original: Original, cursor: NSCursor)] = [:]  // guarded by `lock`

    private static let name = "local.invertedcursor.blank"
    private let conn: ConnFn, register: RegisterFn, setRegistered: SetRegisteredFn
    private let seedFn: SeedFn, setSystem: SetSystemFn
    private let remove: RemoveFn?, dock: DockFn?, setProperty: SetPropFn?, copy: CopyFn?

    private let lock = NSLock()
    private var running = false
    private var lastSeed: Int32 = 0
    private var quiet = 0
    /// Called on the main thread with the cursor another app just set (already blanked again).
    var onForeignCursor: ((NSCursor) -> Void)?
    private let debug = ProcessInfo.processInfo.environment["IC_DEBUG"] != nil

    var seed: Int32 { seedFn() }
    var isHidden: Bool { lock.lock(); defer { lock.unlock() }; return running }
    /// The real arrow while it is replaced (it is the first cursor `swap()` replaces).
    var arrow: NSCursor? { lock.lock(); defer { lock.unlock() }; return swapped[1]?.cursor }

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
        copy = load("SLSCopyRegisteredCursorImages", CopyFn.self)
    }

    private static func transparent(pixels: Int) -> CGImage? {
        CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    private func put(_ name: String, _ images: CFArray, _ size: CGSize, _ hotSpot: CGPoint) -> Bool {
        var s = 0
        return name.withCString {
            register(conn(), $0, true, true, 1, images, size, hotSpot, &s, CGRect(origin: .zero, size: size), 0, 0)
        } == 0
    }

    /// Single-frame cursors only: an animated one (beach ball) stays as it is.
    private func read(_ name: String, as original: String) -> Original? {
        var size = CGSize.zero, hot = CGPoint.zero, frames: UInt = 0, duration: CGFloat = 0
        var images: Unmanaged<CFArray>?
        guard let copy, name.withCString({ copy(conn(), $0, &size, &hot, &frames, &duration, &images) }) == 0,
              let list = images?.takeRetainedValue(), frames == 1 else { return nil }
        return Original(name: original, size: size, hotSpot: hot, images: list)
    }

    // On macOS 26+ the arrow and I-beam are drawn from the "S" names; the old names only read
    // as aliases of them. com.apple.cursor.N exists once some app has used cursor N.
    private static let names = ["com.apple.coregraphics.ArrowS", "com.apple.coregraphics.IBeamS"]
        + (0..<52).map { "com.apple.cursor.\($0)" }

    /// Puts back the originals that a copy which died without `show()` left replaced.
    func recover() {
        for name in Self.names {
            guard let o = read(Self.backup + name, as: name), put(name, o.images, o.size, o.hotSpot) else { continue }
            _ = (Self.backup + name).withCString { remove?(conn(), $0, true) }
        }
    }

    private func swap() {
        guard let blank = Self.transparent(pixels: 64) else { return }
        var found: [Int: (original: Original, cursor: NSCursor)] = [:]
        for name in Self.names where found.count < 63 {
            let saved = read(Self.backup + name, as: name)
            // Smaller ones are placeholders, not what is drawn.
            guard let o = saved ?? read(name, as: name), o.size.width >= 16,
                  saved != nil || put(Self.backup + name, o.images, o.size, o.hotSpot) else { continue }
            let id = found.count + 1
            guard put(name, [blank] as CFArray, Self.swapSize, CGPoint(x: id, y: 0)) else { continue }
            let image = NSImage(size: o.size)
            for cg in o.images as? [CGImage] ?? [] {
                let r = NSBitmapImageRep(cgImage: cg); r.size = o.size; image.addRepresentation(r)
            }
            found[id] = (o, NSCursor(image: image, hotSpot: o.hotSpot))
        }
        lock.lock(); swapped = found; lock.unlock()
    }

    private func unswap() {
        lock.lock(); let all = swapped; swapped = [:]; lock.unlock()
        for (_, s) in all {
            let o = s.original
            if put(o.name, o.images, o.size, o.hotSpot) { _ = (Self.backup + o.name).withCString { remove?(conn(), $0, true) } }
        }
    }

    /// Returns false when the window server refused the blank cursor.
    @discardableResult func hide() -> Bool {
        guard !isHidden else { return true }
        let size = CGSize(width: 16, height: 16)
        guard let blank = Self.transparent(pixels: 32) else { return false }
        // Without this the window server ignores cursor changes from a non-frontmost app.
        _ = setProperty?(conn(), conn(), "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        var s = 0
        let err = Self.name.withCString {
            register(conn(), $0, true, true, 1, [blank] as CFArray, size, .zero, &s,
                     CGRect(origin: .zero, size: size), 0, 0)
        }
        guard err == 0 else { print("register blank cursor failed: \(err)"); return false }
        _ = dock?(conn(), true)  // keep it hidden over the Dock too
        swap()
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
        unswap()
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
            let now = seedFn()
            let alive = running, changed = now != lastSeed
            if !changed { quiet = min(quiet + 1, 601) }
            let idle = quiet > 600
            lock.unlock()
            guard alive else { return }
            if changed {
                // The real cursor is on screen until apply() returns, so only the read that must
                // come first happens before it, right here (waiting for the main thread cost
                // whole frames); the silhouette is worked out afterwards.
                let t0 = DispatchTime.now().uptimeNanoseconds
                let wanted = NSCursor.currentSystem
                lock.lock()
                let known = wanted.flatMap { $0.image.size == Self.swapSize && $0.hotSpot.y == 0 ? swapped[Int($0.hotSpot.x)]?.cursor : nil }
                if known != nil { lastSeed = now }  // already transparent: leave it, or the app sets it again
                lock.unlock()
                if known == nil { apply() }
                if debug {
                    print(known != nil ? "swapped cursor, never shown"
                          : "real cursor shown ~\((DispatchTime.now().uptimeNanoseconds - t0) / 1000) µs + poll")
                }
                if let c = known ?? wanted { DispatchQueue.main.async { self.onForeignCursor?(c) } }
                nudge()
            }
            usleep(idle ? 2_000 : 400)
        }
    }
}

/// Mission Control, the screenshot tools and the lock screen are drawn in window server spaces
/// above every normal window, whatever its level: an overlay left in the user's space disappears
/// under them while the real cursor is still transparent. This moves the overlay windows into a
/// space of our own above those (private SkyLight API; without it they stay where they are).
/// IC_SPACE=n sets the space's level (0 = leave the windows in the user's space).
enum TopSpace {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias CreateFn = @convention(c) (Int32, Int32, Int32) -> Int
    private typealias LevelFn = @convention(c) (Int32, Int, Int32) -> Int32
    private typealias ShowFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddFn = @convention(c) (Int32, Int, CFArray, Int32) -> Int32

    private static let level = ProcessInfo.processInfo.environment["IC_SPACE"].flatMap(Int32.init) ?? 400
    private static let made: (conn: Int32, space: Int, add: AddFn)? = {
        guard level > 0, let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else { return nil }
        func load<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let conn = load("SLSMainConnectionID", ConnFn.self), let create = load("SLSSpaceCreate", CreateFn.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", LevelFn.self), let show = load("SLSShowSpaces", ShowFn.self),
              let add = load("SLSSpaceAddWindowsAndRemoveFromSpaces", AddFn.self) else { return nil }
        let c = conn(), space = create(c, 1, 0)
        _ = setLevel(c, space, level)
        _ = show(c, [space] as CFArray)
        return (c, space, add)
    }()

    static func hold(_ windows: [NSWindow]) {
        guard let made, !windows.isEmpty else { return }
        _ = made.add(made.conn, made.space, windows.map(\.windowNumber) as CFArray, 7)   // 7: out of every other space
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate {
    private var windows: [OverlayWindow] = []
    private var link: CADisplayLink?
    private var lastMouse: CGPoint?
    private var lastSeed: Int32 = 0
    /// nil only when a run that crashed left the arrow transparent, until `hide()` recovers it.
    private var shape = Shape.of(.arrow)
    private let hider = Hider()
    /// IC_FILTER=<case name> wins over the mode saved from the menu.
    private var filterMode = (ProcessInfo.processInfo.environment["IC_FILTER"] ?? UserDefaults.standard.string(forKey: "filter"))
        .flatMap { name in FilterMode.allCases.first { "\($0)" == name } } ?? .step
    /// Fixed Color (0xRRGGBB): set, it replaces the mode above. nil: the mode inverts.
    private var fixedColor = ProcessInfo.processInfo.environment["IC_FILTER"] != nil ? nil
        : UserDefaults.standard.string(forKey: "color").flatMap { Int($0, radix: 16) }
    private static let colors: [(name: String, rgb: Int)] = [
        ("White", 0xFFFFFF), ("Black", 0x000000), ("Red", 0xFF0000), ("Orange", 0xFF7300),
        ("Yellow", 0xEEFF00), ("Green", 0x11FF00), ("Magenta", 0xFF00F7),
    ]
    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    private static let releases = "https://github.com/WicioW/inverted-cursor/releases/latest"
    private static let downloads = "https://github.com/WicioW/inverted-cursor/releases/download"
    private var newVersion: String?   // set once GitHub has a release newer than this build
    private var updating = false
    /// IC_OFFSET=n draws the overlay n points right of the pointer (debug: compare with
    /// the real cursor when running with IC_NOHIDE=1).
    private let debugOffset = ProcessInfo.processInfo.environment["IC_OFFSET"].flatMap(Double.init) ?? 0
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private lazy var guide = Guide(app: self)
    fileprivate var statusButton: NSView? { status.button }
    fileprivate var menu: NSMenu? { status.menu }
    /// Returns when the menu closes.
    fileprivate func openMenu() { status.button?.performClick(nil) }

    func applicationDidFinishLaunching(_ note: Notification) {
        if let s = Shape.of(NSCursor.currentSystem ?? .arrow) { shape = s }
        hider?.onForeignCursor = { [weak self] in self?.readCursor($0) }
        rebuild()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
        if ProcessInfo.processInfo.environment["IC_NOHIDE"] == nil { setHidden(true) }
        if shape == nil, let s = hider?.arrow.flatMap(Shape.of) { shape = s; configureAll() }
        buildMenu()
        checkForUpdate()
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in self?.checkForUpdate() }
        // The guide: once, ever (Skip counts too). A saved mode means an update, not a first
        // launch: the menu has the guide. IC_GUIDE=n shows it anyway, from step n (self-checks).
        let d = UserDefaults.standard, env = ProcessInfo.processInfo.environment
        let first = !d.bool(forKey: Guide.shownKey) && d.object(forKey: "filter") == nil && env["IC_SECONDS"] == nil
        d.set(true, forKey: Guide.shownKey)
        // What's New: once, on the first launch of a version that has news. Not after a new
        // install: that one gets the guide. IC_WHATSNEW=1 shows it anyway (self-checks).
        let last = d.string(forKey: WhatsNew.lastKey)
        if let v = Self.version, env["IC_SECONDS"] == nil { d.set(v, forKey: WhatsNew.lastKey) }
        if first || env["IC_GUIDE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.guide.start(at: max(1, env["IC_GUIDE"].flatMap(Int.init) ?? 1) - 1)
            }
        } else if env["IC_SECONDS"] == nil, let v = Self.version, last != v || env["IC_WHATSNEW"] != nil {
            // The support window comes with every update, after What's New is closed: one at a time.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                if WhatsNew.all[v] != nil { self.showWhatsNew(from: last) { SupportWindow.show(app: self) } }
                else { SupportWindow.show(app: self) }
            }
        }
    }

    /// Asks GitHub for the latest release and offers it in the menu when it is newer.
    /// `manual` (the menu's Check for Updates) also says what it found.
    /// IC_UPDATE=1 installs it at once (unattended self-checks).
    private func checkForUpdate(manual: Bool = false) {
        guard let current = Self.version,
              let url = URL(string: "https://api.github.com/repos/WicioW/inverted-cursor/releases/latest") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let tag = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["tag_name"] as? String
            let latest = tag.map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }   // nil: no answer
            let newer = latest.map { $0.compare(current, options: .numeric) == .orderedDescending } ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                if newer { self.newVersion = latest; self.buildMenu() }
                if newer, ProcessInfo.processInfo.environment["IC_UPDATE"] != nil { return self.installUpdate() }
                guard manual else { return }
                let alert = NSAlert()
                if newer, let latest {
                    alert.messageText = "InvertedCursor \(latest) is available"
                    alert.informativeText = "You have \(current)."
                    alert.addButton(withTitle: "Install Update")
                    alert.addButton(withTitle: "Later")
                } else if latest != nil {
                    alert.messageText = "InvertedCursor is up to date"
                    alert.informativeText = "\(current) is the latest version."
                } else {
                    alert.alertStyle = .warning
                    alert.messageText = "Could not check for updates"
                    alert.informativeText = "GitHub did not answer. Check your connection and try again."
                }
                NSApp.activate(ignoringOtherApps: true)   // no Dock icon: the alert would open behind
                if alert.runModal() == .alertFirstButtonReturn, newer { self.installUpdate() }
            }
        }.resume()
    }

    /// Downloads the release's zip, checks its SHA-256 against the published one, puts the new
    /// bundle in place of this one and starts it. The app downloads the file itself, so it gets
    /// no quarantine mark and macOS does not block the new copy. If anything fails, opens the
    /// releases page instead (the manual way).
    @objc private func installUpdate() {
        let here = Bundle.main.bundleURL
        guard let v = newVersion, !updating else { return }
        guard here.pathExtension == "app" else { return openReleases() }
        updating = true; buildMenu()
        DispatchQueue.global().async { [self] in
            let fm = FileManager.default
            var ok = false
            if let from = URL(string: "\(Self.downloads)/v\(v)/InvertedCursor-\(v).zip"),
               let zip = try? Data(contentsOf: from),
               let sum = try? String(contentsOf: from.appendingPathExtension("sha256"), encoding: .utf8),
               sum.hasPrefix(SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()),
               let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true) {
                let file = dir.appendingPathComponent("update.zip"), new = dir.appendingPathComponent("InvertedCursor.app")
                if (try? zip.write(to: file)) != nil,
                   let unzip = try? Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", file.path, dir.path]) {
                    unzip.waitUntilExit()
                    ok = unzip.terminationStatus == 0 && Bundle(url: new)?.bundleIdentifier == Bundle.main.bundleIdentifier
                        && (try? fm.replaceItemAt(here, withItemAt: new)) != nil
                }
                try? fm.removeItem(at: dir)
            }
            DispatchQueue.main.async {
                guard ok else { self.updating = false; self.buildMenu(); return self.openReleases() }
                // The new copy starts once this one is gone: only one may run (see the lock below).
                _ = try? Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: [
                    "-c", "while kill -0 $0 2>/dev/null; do sleep 0.2; done; open \"$1\"", "\(getpid())", here.path])
                self.quit()
            }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        hider?.show()
        watchdog.fileHandleForWriting.write(Data([1]))  // restored: nothing for the watchdog to do
    }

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
    private func readCursor(_ cursor: NSCursor? = NSCursor.currentSystem) {
        guard let s = cursor.flatMap(Shape.of) else { return }
        shape = s
        // One transaction: a new shape at the old hot spot's position would jump for a frame.
        CATransaction.begin()
        configureAll()
        place(NSEvent.mouseLocation)
        CATransaction.commit()
    }

    private func configureAll() {
        guard let shape else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        windows.forEach { $0.configure(shape: shape, filter: filterMode, color: fixedColor) }
        CATransaction.commit()
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.compactMap(OverlayWindow.init)
        if windows.isEmpty { print("CABackdropLayer unavailable: nothing to draw") }
        configureAll()
        windows.forEach { $0.orderFrontRegardless() }
        TopSpace.hold(windows)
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
        hider?.nudge()
        place(mouse)
    }

    private func place(_ mouse: CGPoint) {
        lastMouse = mouse
        guard let shape else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for w in windows {
            w.holder.position = CGPoint(
                x: mouse.x - w.frame.minX - shape.hotSpot.x + debugOffset,
                y: mouse.y - w.frame.minY - (shape.size.height - shape.hotSpot.y))
        }
        CATransaction.commit()
    }

    // MARK: Menu (variants to compare by eye)

    /// A computer mouse, left half solid and right half outlined, the wheel swapped on each side
    /// (the app icon's picture in one color). Not an arrow: that reads as a second pointer.
    /// A template image: macOS colors it for a light or dark menu bar.
    private static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let outline = NSBezierPath(roundedRect: NSRect(x: 5.1, y: 2.1, width: 7.8, height: 13.8), xRadius: 3.9, yRadius: 3.9)
            outline.lineWidth = 1.2
            outline.stroke()
            NSRect(x: 9, y: 4.2, width: 0.9, height: 3).fill()   // wheel, right half
            // Left half of the body, minus the wheel's left half (even-odd).
            let solid = NSBezierPath(roundedRect: NSRect(x: 4.5, y: 1.5, width: 9, height: 15), xRadius: 4.5, yRadius: 4.5)
            solid.appendRect(NSRect(x: 8.1, y: 4.2, width: 1.8, height: 3))
            solid.windingRule = .evenOdd
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 9, height: 18)).addClip()
            solid.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
    /// The same picture in blue: an update waits, seen without opening the menu. A template image
    /// keeps no color, so this one is not a template; the blue is read at every draw (light and dark).
    private static let updateIcon = NSImage(size: menuBarIcon.size, flipped: false) { r in
        menuBarIcon.draw(in: r)
        NSColor.systemBlue.set()
        r.fill(using: .sourceAtop)
        return true
    }

    private func buildMenu() {
        let name = newVersion.map { "InvertedCursor: update \($0) available" } ?? "InvertedCursor"
        status.button?.image = newVersion == nil ? Self.menuBarIcon : Self.updateIcon
        status.button?.setAccessibilityLabel(name)   // VoiceOver: the icon alone has no name, and no color
        status.button?.toolTip = name
        let menu = NSMenu()
        /// `symbol`: an SF Symbol before the title; `image`: a picture with its own color.
        func item(_ title: String, _ sel: Selector?, on: Bool = false, tag: Int = 0, symbol: String? = nil, image: NSImage? = nil) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.tag = tag
            i.image = image ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            // macOS 27 hides menu item images unless the item asks for them.
            if i.image != nil, #available(macOS 27.0, *) { i.preferredImageVisibility = .visible }
            menu.addItem(i)
        }
        // Updates first: nobody looks for them at the bottom of the list.
        if let newVersion {
            // A blue banner: the same news as the blue menu bar icon.
            item(updating ? "Updating…" : "Install Update \(newVersion)", updating ? nil : #selector(installUpdate))
            menu.items.last?.view = UpdateBanner(version: newVersion, updating: updating)
            menu.addItem(.separator())
        } else if Self.version != nil {
            item("Check for Updates…", #selector(checkNow), symbol: "arrow.triangle.2.circlepath")
            menu.addItem(.separator())
        }
        item("Hide System Cursor", #selector(toggleHide), on: hider?.isHidden ?? false, symbol: "cursorarrow.slash")
        menu.addItem(.separator())
        for (n, mode) in FilterMode.allCases.enumerated() {   // one choice of four: the checkmark is enough
            item(mode.rawValue, #selector(pickFilter), on: fixedColor == nil && filterMode == mode, tag: n)
        }
        // Fixed Color: seven ready colors, then the system color panel for any other.
        func swatch(_ rgb: Int) -> NSImage {
            NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
                let dot = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
                NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1).setFill()
                dot.fill()
                NSColor.tertiaryLabelColor.setStroke(); dot.stroke()   // white and black show on any menu
                return true
            }
        }
        item("Fixed Color", nil, on: fixedColor != nil)
        let fixed = menu.items.last, main = menu
        do {
            let menu = NSMenu()   // `item` adds to the nearest `menu`: shadow it for the submenu
            func row(_ title: String, _ sel: Selector, on: Bool, tag: Int, image: NSImage?) {
                let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                i.target = self; i.state = on ? .on : .off; i.tag = tag; i.image = image
                if image != nil, #available(macOS 27.0, *) { i.preferredImageVisibility = .visible }
                menu.addItem(i)
            }
            for c in Self.colors { row(c.name, #selector(pickColor), on: fixedColor == c.rgb, tag: c.rgb, image: swatch(c.rgb)) }
            menu.addItem(.separator())
            let own = fixedColor.flatMap { rgb in Self.colors.contains { $0.rgb == rgb } ? nil : rgb }   // a color from the panel
            row("Choose Color…", #selector(chooseColor), on: own != nil, tag: 0, image: own.map(swatch))
            main.setSubmenu(menu, for: fixed!)
        }
        menu.addItem(.separator())
        if Bundle.main.bundleIdentifier != nil {   // a login item needs the .app bundle
            item("Start at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled, symbol: "arrow.right.circle")
            menu.addItem(.separator())
        }
        item("How to Use InvertedCursor…", #selector(showGuide), symbol: "questionmark.circle")
        if let v = Self.version, WhatsNew.all[v] != nil { item("What's New in \(v)…", #selector(showWhatsNewAgain), symbol: "sparkles") }
        // A menu draws a symbol in the text color whatever its configuration: paint a copy instead.
        var coral: NSImage?
        if let cup = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil) {
            let painted = NSImage(size: cup.size), r = NSRect(origin: .zero, size: cup.size)
            painted.lockFocus()
            cup.draw(in: r)
            NSColor(red: 1, green: 0.37, blue: 0.36, alpha: 1).set()  // Ko-fi's coral
            r.fill(using: .sourceAtop)
            painted.unlockFocus()
            coral = painted
        }
        item("Support on Ko-fi…", #selector(openSupport), image: coral)
        menu.addItem(.separator())
        if let v = Self.version { item("InvertedCursor \(v)", nil) }   // no action: greyed out
        item("Quit", #selector(quit), symbol: "power")
        menu.items.last?.keyEquivalent = "q"
        status.menu = menu
    }

    @objc private func toggleHide() { setHidden(!(hider?.isHidden ?? false)); buildMenu() }
    @objc fileprivate func pickFilter(_ sender: NSMenuItem) {
        filterMode = FilterMode.allCases[sender.tag]; fixedColor = nil; configureAll(); buildMenu()
        UserDefaults.standard.set("\(filterMode)", forKey: "filter")
        UserDefaults.standard.removeObject(forKey: "color")
    }
    private func setColor(_ rgb: Int) {
        fixedColor = rgb; configureAll(); buildMenu()
        UserDefaults.standard.set(String(format: "%06X", rgb), forKey: "color")
    }
    @objc private func pickColor(_ sender: NSMenuItem) { setColor(sender.tag) }
    /// The system color panel: the pointer follows it while the user drags.
    @objc private func chooseColor() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false; panel.isContinuous = true
        panel.setTarget(self); panel.setAction(#selector(colorChanged))
        NSApp.activate(ignoringOtherApps: true)   // no Dock icon: without this the panel opens behind
        panel.orderFrontRegardless()
    }
    @objc private func colorChanged(_ panel: NSColorPanel) {
        guard let c = panel.color.usingColorSpace(.sRGB) else { return }
        setColor(Int((c.redComponent * 255).rounded()) << 16 | Int((c.greenComponent * 255).rounded()) << 8 | Int((c.blueComponent * 255).rounded()))
    }
    @objc fileprivate func showGuide() { guide.start() }
    @objc private func showWhatsNewAgain() { showWhatsNew(from: nil) }
    /// `last`: the version that ran before this one, when known. `then` runs once it is closed.
    private func showWhatsNew(from last: String?, then: (() -> Void)? = nil) {
        guard let v = Self.version, let news = WhatsNew.all[v], let anchor = status.button else { return }
        WhatsNew.show(news, version: v, from: last == v ? nil : last, at: anchor, then: then)
    }
    @objc private func checkNow() { checkForUpdate(manual: true) }
    @objc fileprivate func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { print("start at login: \(error.localizedDescription)") }
        buildMenu()
    }
    @objc private func openReleases() { NSWorkspace.shared.open(URL(string: Self.releases)!) }
    @objc fileprivate func openSupport() { NSWorkspace.shared.open(URL(string: "https://ko-fi.com/wiciow")!) }  // also README, .github/FUNDING.yml
    @objc fileprivate func openRepo() { NSWorkspace.shared.open(URL(string: "https://github.com/WicioW/inverted-cursor")!) }
    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - Guide

/// How to use the app. The first step hangs from the menu bar icon; the others open the icon's
/// menu and point an arrow at the item they describe. Skip on every step. Shown once on the
/// first launch and again from the menu.
final class Guide: NSObject {
    static let shownKey = "guideShown"
    /// `item`: the action of the menu item the step points at; nil for the icon itself.
    private static let all: [(title: String, text: String, item: Selector?)] = [
        ("Your pointer is inverted",
         "Move it around, over this bubble too. Every pixel of the pointer takes the opposite color of what is under it, so you can see it on any background.", nil),
        ("Pick a look",
         "Four looks that invert, and Fixed Color for one color of your own. Click one now to try it, or change it here at any time.", #selector(App.pickFilter)),
        ("Start at Login",
         "Turn this on and the inverted pointer is there after every restart.", #selector(App.toggleLogin)),
        ("This guide",
         "Opens again from here. Check for Updates… at the top of the menu looks for a new version now.", #selector(App.showGuide)),
        ("Quit",
         "Brings the normal pointer back at once.", #selector(App.quit)),
        ("Support",
         "InvertedCursor is free and stays free. If it helps you, you can buy me a coffee here.", #selector(App.openSupport)),
    ]
    private unowned let app: App
    private let popover = NSPopover()
    private let bubble = Bubble()
    private var steps = Guide.all
    private var index = 0
    private var run = 0          // one per popover or menu session: a timer left from an earlier one does nothing
    private var inMenu = false   // the menu is open for the guide
    private var closing = false  // the guide closes the menu itself: not the user's Skip
    private var menuFrame = NSRect.zero

    // Skip, Back and Next of the menu steps: the menu's last row. A click outside an open menu
    // closes it, a click in an item's own view does not, so the menu stays open from step to step.
    private let navLine = NSMenuItem.separator(), navItem = NSMenuItem()
    private let navCount = NSTextField(labelWithString: "")
    private lazy var navSkip = button("Skip", #selector(finish))
    private lazy var navBack = button("Back", #selector(goBack))
    private lazy var navNext = button("Next", #selector(goNext))

    init(app: App) {
        self.app = app
        super.init()
        popover.behavior = .applicationDefined   // stays while the user tries what it describes
        navCount.font = .systemFont(ofSize: NSFont.smallSystemFontSize); navCount.textColor = .secondaryLabelColor
        let row = NSStackView(views: [navCount, NSView(), navSkip, navBack, navNext])   // the empty view pushes the buttons right
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 10)
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 36)
        row.autoresizingMask = .width   // the menu's width
        navItem.view = row
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.controlSize = .small; b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return b
    }

    func start(at first: Int = 0) {
        steps = Self.all.filter { step in step.item == nil || app.menu?.items.contains { $0.action == step.item } == true }
        index = min(first, steps.count - 1); present()
    }

    /// Timers run while a menu tracks the mouse; the main dispatch queue does not.
    private func later(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in work() }, forMode: .common)
    }

    /// Count, title and text of the step; `buttons` go below them (the popover's own).
    private func card(_ buttons: NSView? = nil) -> NSStackView {
        let step = steps[index]
        let count = NSTextField(labelWithString: "\(index + 1) of \(steps.count)")
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize); count.textColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: step.title)
        title.font = .boldSystemFont(ofSize: 15)
        let text = NSTextField(wrappingLabelWithString: step.text)
        let stack = NSStackView(views: [count, title, text] + (buttons.map { [$0] } ?? []))
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.setCustomSpacing(2, after: count)
        stack.setCustomSpacing(16, after: text)
        let width: CGFloat = buttons == nil ? 250 : 300
        text.preferredMaxLayoutWidth = width
        stack.widthAnchor.constraint(equalToConstant: width + 32).isActive = true   // the text + the insets
        buttons?.widthAnchor.constraint(equalToConstant: width).isActive = true
        return stack
    }

    private func present() {
        guard steps.indices.contains(index) else { return finish() }
        let last = index == steps.count - 1
        guard steps[index].item == nil else {
            popover.close()
            navCount.stringValue = "Guide · \(index + 1) of \(steps.count)"
            navSkip.isHidden = last; navBack.isHidden = index == 0; navNext.title = last ? "Done" : "Next"
            return inMenu ? point(tries: 2) : openMenu()
        }
        run += 1
        let token = run, wait = inMenu ? 0.25 : 0   // the menu's closing animation
        closeMenu()
        later(wait) { [self] in
            guard token == run, let anchor = app.statusButton else { return }
            let skip = NSButton(title: index == 0 ? "Not Now" : "Skip", target: self, action: #selector(finish))
            skip.keyEquivalent = "\u{1b}"; skip.isHidden = last
            let back = NSButton(title: "Back", target: self, action: #selector(goBack))
            back.isHidden = index == 0
            let next = NSButton(title: last ? "Done" : index == 0 ? "Show Me Around" : "Next", target: self, action: #selector(goNext))
            next.keyEquivalent = "\r"
            let stack = card(NSStackView(views: [skip, NSView(), back, next]))   // the empty view pushes the pair right
            let controller = NSViewController()
            controller.view = stack
            popover.contentViewController = controller
            popover.contentSize = stack.fittingSize
            NSApp.activate(ignoringOtherApps: true)   // no Dock icon: without this the bubble takes no keys
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    /// Opens the icon's menu with the guide's row in it, for all the menu steps in a row.
    /// The app must not be activated here: that closes the menu at once.
    private func openMenu() {
        run += 1
        let token = run
        later(0) { [self] in
            guard token == run, let menu = app.menu else { return }
            menu.addItem(navLine); menu.addItem(navItem)
            inMenu = true; closing = false
            point(tries: 20)
            app.openMenu()   // returns when the menu closes
            inMenu = false
            bubble.orderOut(nil)
            for item in [navLine, navItem] { item.menu?.removeItem(item) }
            let picked = menuFrame.contains(NSEvent.mouseLocation)   // an item of the menu: the step is done
            guard token == run, !closing else { return }
            later(0.05) { [self] in   // after the chosen item's action: How to Use… starts the guide again
                guard token == run else { return }
                if picked { index += 1; present() } else { finish() }   // away from the menu, or Esc: Skip
            }
        }
    }

    private func closeMenu() {
        guard inMenu else { return }
        closing = true
        app.menu?.cancelTracking()
    }

    /// Puts the bubble beside the step's menu item. The menu lays out after it opens: wait
    /// until the item has a place on screen.
    private func point(tries: Int) {
        let token = run
        later(0.05) { [self] in
            guard token == run, inMenu, let items = app.menu?.items, let action = steps[index].item else { return }
            let frames = items.map { $0.accessibilityFrame() }.filter { $0.width > 0 }
            if let item = items.first(where: { $0.action == action })?.accessibilityFrame(), item.width > 0, let first = frames.first {
                menuFrame = frames.reduce(first) { $0.union($1) }
                bubble.show(card(), item: item, menu: menuFrame)
            } else if tries > 0 {
                point(tries: tries - 1)
            }
        }
    }

    @objc private func goBack() { index -= 1; present() }
    @objc private func goNext() { index += 1; present() }
    @objc private func finish() { run += 1; closeMenu(); popover.close(); bubble.orderOut(nil) }
}

/// The guide's bubble beside the open menu, its tail on the described item. A window above the
/// menu: a popover needs a view to hang from, and a menu item has none.
final class Bubble: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        ignoresMouseEvents = true   // nothing to click in it: a click on it is a click away from the menu
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    }

    func show(_ stack: NSView, item: NSRect, menu: NSRect) {
        let tail: CGFloat = 10, size = stack.fittingSize, width = size.width + tail
        let screen = NSScreen.screens.first { $0.frame.intersects(menu) }?.visibleFrame ?? menu
        let onLeft = menu.minX - 6 - width >= screen.minX   // room left of the menu; else right
        let y = max(screen.minY, min(item.midY + 34, screen.maxY) - size.height)
        let shape = Backing(tailOnRight: onLeft, tailY: min(max(item.midY - y, 22), size.height - 22))
        stack.frame = NSRect(x: onLeft ? 0 : tail, y: 0, width: size.width, height: size.height)
        shape.addSubview(stack)
        contentView = shape
        setFrame(NSRect(x: onLeft ? menu.minX - 6 - width : menu.maxX + 6, y: y, width: width, height: size.height), display: true)
        orderFrontRegardless()
        invalidateShadow()
    }

    private final class Backing: NSView {
        private let tailOnRight: Bool, tailY: CGFloat
        init(tailOnRight: Bool, tailY: CGFloat) {
            self.tailOnRight = tailOnRight; self.tailY = tailY
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirty: NSRect) {
            let tail: CGFloat = 10
            let body = NSRect(x: tailOnRight ? 0 : tail, y: 0, width: bounds.width - tail, height: bounds.height)
            let path = NSBezierPath(roundedRect: body, xRadius: 12, yRadius: 12)
            let x = tailOnRight ? body.maxX : body.minX
            path.move(to: NSPoint(x: x, y: tailY - 9))
            path.line(to: NSPoint(x: tailOnRight ? bounds.maxX : 0, y: tailY))
            path.line(to: NSPoint(x: x, y: tailY + 9))
            path.close()
            NSColor.windowBackgroundColor.setFill()
            path.fill()
        }
    }
}

// MARK: - What's New

/// What an update brought: a bubble under the menu bar icon, shown once on the first launch of a
/// version with an entry here, and again from the menu. The text lives in the code, not in the
/// release notes on GitHub: it works offline and always matches the installed version.
/// Before a release with news, add an entry with the new version number.
enum WhatsNew {
    static let lastKey = "lastVersion"
    static let all: [String: [(symbol: String, title: String, text: String)]] = [
        "0.1.15": [   // the news of 0.1.14, which lost all-white cursors and was replaced within hours
            ("cursorarrow", "A thinner pointer with an edge",
             "Every pointer has the width of the macOS one again. Its white edge is now black or white, whichever stands out."),
            ("hand.point.up.left", "Hands and magnifiers show their details",
             "The lines of the hand and the plus and minus in the magnifier are back."),
            ("circle.lefthalf.filled", "Pure Invert is the dark part only",
             "It has no edge, as on Windows. Pure Invert + Outline keeps the edge."),
            ("paintpalette", "Fixed Color",
             "A pointer in one color: seven in the menu, or any other from Choose Color… Its edge is black or white, whichever the background needs."),
        ],
    ]
    private static let popover = NSPopover()

    static func show(_ news: [(symbol: String, title: String, text: String)], version: String, from last: String?, at anchor: NSView, then: (() -> Void)?) {
        let width: CGFloat = 270, icon: CGFloat = 24
        func label(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor, wraps: CGFloat? = nil) -> NSTextField {
            let l = wraps == nil ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
            l.font = font; l.textColor = color
            if let wraps { l.preferredMaxLayoutWidth = wraps }
            return l
        }
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        var views: [NSView] = [label("New in InvertedCursor \(version)", .boldSystemFont(ofSize: 15))]
        if let last { views.append(label("Updated from \(last)", small, .secondaryLabelColor)) }
        for n in news {
            let image = NSImageView(image: NSImage(systemSymbolName: n.symbol, accessibilityDescription: nil) ?? NSImage())
            image.contentTintColor = .controlAccentColor
            image.widthAnchor.constraint(equalToConstant: icon).isActive = true
            let words = NSStackView(views: [label(n.title, .boldSystemFont(ofSize: NSFont.systemFontSize)),
                                            label(n.text, small, .secondaryLabelColor, wraps: width - icon - 8)])
            words.orientation = .vertical; words.alignment = .leading; words.spacing = 2
            let row = NSStackView(views: [image, words])
            row.alignment = .top; row.spacing = 8
            views.append(row)
        }
        let done = NSButton(title: "Got It", target: popover, action: #selector(NSPopover.performClose(_:)))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), done])   // the empty view pushes the button right
        buttons.widthAnchor.constraint(equalToConstant: width).isActive = true
        views.append(buttons)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.setCustomSpacing(last == nil ? 12 : 2, after: views[0])
        stack.widthAnchor.constraint(equalToConstant: width + 32).isActive = true
        let controller = NSViewController()
        controller.view = stack
        popover.behavior = .applicationDefined   // a click elsewhere must not lose it: it shows once
        popover.contentViewController = controller
        popover.contentSize = stack.fittingSize
        NSApp.activate(ignoringOtherApps: true)   // no Dock icon: without this Return does not reach Got It
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        guard let then else { return }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { _ in
            token.map(NotificationCenter.default.removeObserver)
            then()
        }
    }
}

// MARK: - Update banner

/// The first row of the menu while an update waits. The whole row installs, not only its button.
/// systemBlue, not the user's accent color: it must match the blue menu bar icon.
final class UpdateBanner: NSView {
    private let version: String, updating: Bool

    init(version: String, updating: Bool) {
        self.version = version; self.updating = updating
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 52))
        autoresizingMask = .width   // the menu's width
        setAccessibilityElement(true)
        setAccessibilityRole(updating ? .staticText : .button)
        setAccessibilityLabel(updating ? "Updating to \(version)" : "Update \(version) available, install")
    }
    required init?(coder: NSCoder) { nil }
    override var allowsVibrancy: Bool { false }   // the menu would wash the blue out

    override func draw(_ dirty: NSRect) {
        let box = bounds.insetBy(dx: 5, dy: 3), lit = !updating && enclosingMenuItem?.isHighlighted == true
        let blue = NSColor.systemBlue
        (lit ? blue.blended(withFraction: 0.15, of: .black) ?? blue : blue).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()

        func text(_ t: String, _ font: NSFont, _ color: NSColor = .white) -> NSAttributedString {
            NSAttributedString(string: t, attributes: [.font: font, .foregroundColor: color])
        }
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let look = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [.white]))
        if let arrow = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)?.withSymbolConfiguration(look) {
            arrow.draw(in: NSRect(x: box.minX + 20 - arrow.size.width / 2, y: box.midY - arrow.size.height / 2,
                                  width: arrow.size.width, height: arrow.size.height))
        }
        text(updating ? "Updating…" : "Update available", .systemFont(ofSize: 13, weight: .semibold)).draw(at: NSPoint(x: box.minX + 38, y: box.midY))
        text("Version \(version)", small).draw(at: NSPoint(x: box.minX + 38, y: box.midY - 16))
        guard !updating else { return }
        let label = text("Install", .systemFont(ofSize: 12, weight: .semibold), .systemBlue), size = label.size()
        let button = NSRect(x: box.maxX - 10 - size.width - 20, y: box.midY - 11, width: size.width + 20, height: 22)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: button, xRadius: 5, yRadius: 5).fill()
        label.draw(at: NSPoint(x: button.minX + 10, y: button.midY - size.height / 2))
    }

    override func mouseUp(with event: NSEvent) { _ = accessibilityPerformPress() }
    /// A row with its own view neither closes the menu nor sends its action: do both here.
    override func accessibilityPerformPress() -> Bool {
        guard let item = enclosingMenuItem, let action = item.action else { return false }
        item.menu?.cancelTracking()
        DispatchQueue.main.async { NSApp.sendAction(action, to: item.target, from: item) }
        return true
    }
}

// MARK: - Support window

/// Asks for support once after every update, never after a new install. Done, Return, Esc and the
/// close button all just close it. IC_WHATSNEW=1 brings it up as well (self-checks).
final class SupportWindow: NSWindow {
    private static var shown: SupportWindow?

    static func show(app: App) {
        let w = SupportWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        w.title = "Support InvertedCursor"   // for VoiceOver: the content has its own heading
        w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.contentView = content(app: app, window: w)
        w.setContentSize(w.contentView!.fittingSize)
        w.center()
        shown = w
        NSApp.activate(ignoringOtherApps: true)   // no Dock icon: it would open behind
        w.makeKeyAndOrderFront(nil)
    }
    override func cancelOperation(_ sender: Any?) { close() }

    static func content(app: App, window: NSWindow) -> NSView {
        let width: CGFloat = 380
        // The heart in the window's colors swapped: the app's own theme.
        let heart = NSImageView(image: NSImage(size: NSSize(width: 40, height: 40), flipped: false) { r in
            NSColor.labelColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
            let look = NSImage.SymbolConfiguration(pointSize: 19, weight: .regular).applying(.init(paletteColors: [.windowBackgroundColor]))
            if let h = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: nil)?.withSymbolConfiguration(look) {
                h.draw(in: NSRect(x: r.midX - h.size.width / 2, y: r.midY - h.size.height / 2, width: h.size.width, height: h.size.height))
            }
            return true
        })
        let title = NSTextField(labelWithString: "Help InvertedCursor keep growing")
        title.font = .boldSystemFont(ofSize: 17)
        let head = NSStackView(views: [heart, title])
        head.spacing = 12

        let text = NSTextField(wrappingLabelWithString: "InvertedCursor is free, with no ads and no tracking. If it helps you, Ko-fi is the only way to fund its development.")
        text.textColor = .secondaryLabelColor
        text.preferredMaxLayoutWidth = width

        let kofi = NSButton(title: "", target: app, action: #selector(App.openSupport))
        kofi.isBordered = false; kofi.wantsLayer = true
        kofi.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0.37, blue: 0.36, alpha: 1).cgColor   // Ko-fi's coral
        kofi.layer?.cornerRadius = 7
        kofi.attributedTitle = NSAttributedString(string: " Support on Ko-fi", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white])
        kofi.image = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.white])))
        kofi.imagePosition = .imageLeading; kofi.imageHugsTitle = true   // else the cup sticks to the edge
        kofi.widthAnchor.constraint(equalToConstant: kofi.intrinsicContentSize.width + 28).isActive = true
        kofi.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let star = NSButton(title: " A star on GitHub helps more people find it.", target: app, action: #selector(App.openRepo))
        star.isBordered = false; star.font = .systemFont(ofSize: 12); star.contentTintColor = .secondaryLabelColor
        star.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        star.imagePosition = .imageLeading

        let thanks = NSTextField(labelWithString: "Thank you for using it.")
        thanks.font = .systemFont(ofSize: 12); thanks.textColor = .secondaryLabelColor
        let done = NSButton(title: "Done", target: window, action: #selector(NSWindow.close))
        done.keyEquivalent = "\r"
        let foot = NSStackView(views: [thanks, NSView(), done])   // the empty view pushes the button right
        foot.widthAnchor.constraint(equalToConstant: width).isActive = true

        let stack = NSStackView(views: [head, text, kofi, star, foot])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 36, left: 24, bottom: 20, right: 24)
        stack.widthAnchor.constraint(equalToConstant: width + 48).isActive = true   // the text + the insets
        return stack
    }
}

// One copy per user: the cursor swap is shared by the whole session, so a second copy would take
// it away from the first when it quits. The lock is released by the system when the process
// ends, however it ends.
let lockFile = open(NSTemporaryDirectory() + "local.invertedcursor.lock", O_CREAT | O_RDWR, 0o600)

// The watchdog: this binary again, started by the app below. Its stdin is a pipe that only the
// app holds open, so reading ends when the app does. If the app did not say first that it
// restored the cursors (a crash, kill -9), the watchdog puts them back, unless a new copy
// already runs (that one finds the saved originals itself).
if CommandLine.arguments.dropFirst().first == "--watchdog" {
    signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)  // Ctrl+C and pkill reach it too: outlive the app
    let restored = !FileHandle.standardInput.readDataToEndOfFile().isEmpty
    if !restored, lockFile >= 0, flock(lockFile, LOCK_EX | LOCK_NB) == 0 { Hider()?.recover() }
    exit(0)
}

if lockFile < 0 || flock(lockFile, LOCK_EX | LOCK_NB) != 0 {
    FileHandle.standardError.write(Data("InvertedCursor is already running\n".utf8))
    exit(0)
}
let watchdog = Pipe()
do {
    let p = Process()
    p.executableURL = Bundle.main.executableURL
    p.arguments = ["--watchdog"]
    p.standardInput = watchdog
    try? p.run()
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
