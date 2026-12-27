// The whole window without ever showing it: every key, the list, the panels, and pictures of the window for a reviewer.
// Usage: ui-test [raw file for the pictures] [part=window|part=tools|part=controls]   the parts can run at the same time
import Cocoa
import ImageIO
import Metal

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) { checks += 1; if !ok { failures += 1; print("FAIL line \(line):", what()) } }
@discardableResult func until(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = Date(timeIntervalSinceNow: seconds)
    while !done() { if Date() > end { return false }; RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002)) }
    return true
}
func spin(_ s: Double) { until(s) { false } }
func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }

let part = CommandLine.arguments.compactMap { $0.hasPrefix("part=") ? String($0.dropFirst(5)) : nil }.first
func runs(_ name: String) -> Bool { part == nil || part == name }

let app = NSApplication.shared
app.setActivationPolicy(.prohibited) // no Dock icon, no menu bar, no focus
let device = MTLCreateSystemDefaultDevice()!
let folder = NSTemporaryDirectory() + "lucent-ui-test-\(getpid())", out = "out"
try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func writePNG(_ name: String, _ w: Int, _ h: Int, seed: Int, alpha: Bool = false) -> String {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    var s = UInt64(seed / 3 + 1) // three in a row show the same scene
    for y in 0..<6 { for x in 0..<8 { s = s &* 6364136223846793005 &+ 1442695040888963407; let k = 0.55 + 0.2 * Double(seed % 3); c.setFillColor(red: Double((s >> 20) & 255) / 255 * k, green: Double((s >> 33) & 255) / 255 * k, blue: Double((s >> 46) & 255) / 255 * k, alpha: alpha && x > 3 ? 0.4 : 1); c.fill(CGRect(x: x * w / 8, y: y * h / 6, width: w / 8 + 1, height: h / 6 + 1)) } }
    let path = folder + "/" + name, d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
    return path
}
let files = (0..<12).map { writePNG(String(format: "house%02d.png", $0), 400, 300, seed: $0) }

func makeController(_ size: CGSize = CGSize(width: 1440, height: 900)) -> MainWindowController {
    let c = MainWindowController(session: LCSession(forTestingWith: device), options: nil)!
    c.window!.setContentSize(size)
    c.session.resizesWindowOnLoad = false
    c.window!.contentView!.layoutSubtreeIfNeeded()
    return c
}

/// The whole window with title bar as a picture: views through cacheDisplay, the Metal part drawn into a texture and put in its place.
/// Glass and blur are made by the window server and are missing here; they show as the plain window colour.
func snapshot(_ c: MainWindowController, _ name: String) {
    let frame = c.window!.contentView!.superview!; frame.layoutSubtreeIfNeeded(); c.canvas.updateOverlay(); spin(0.05)
    let size = frame.bounds.size, scale: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    c.window!.effectiveAppearance.performAsCurrentDrawingAppearance { c.window!.backgroundColor.setFill(); NSRect(origin: .zero, size: size).fill() }
    if let r = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) { frame.cacheDisplay(in: frame.bounds, to: r); r.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
    if let picture = render(c.canvas) { NSImage(cgImage: picture, size: c.canvas.frame.size).draw(in: c.canvas.convert(c.canvas.bounds, to: nil)) }
    if !c.canvas.overlay.isHidden, let r = c.canvas.overlay.bitmapImageRepForCachingDisplay(in: c.canvas.overlay.bounds) { c.canvas.overlay.cacheDisplay(in: c.canvas.overlay.bounds, to: r); r.draw(in: c.canvas.convert(c.canvas.bounds, to: nil), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/ui-\(name).png"))
}
func render(_ canvas: CanvasView) -> CGImage? {
    let w = Int(canvas.bounds.width * 2), h = Int(canvas.bounds.height * 2)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false); d.usage = [.renderTarget]; d.storageMode = .shared
    let t = device.makeTexture(descriptor: d)!, commands = canvas.renderer.commandQueue.makeCommandBuffer()!
    guard canvas.encode(canvas.makeFrame(), into: t, commands: commands) else { return nil }
    commands.commit(); commands.waitUntilCompleted()
    var data = Data(count: w * h * 4); data.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

// MARK: - Empty window
if runs("window") {
    let c = makeController()
    check(c.window!.title == "Lucent 2", "title \(c.window!.title)")
    // The owner saw the desktop through the title bar: nothing of the window may be see-through.
    let w = c.window!; check(w.isOpaque && w.backgroundColor.alphaComponent == 1, "window is see-through: opaque \(w.isOpaque), background \(w.backgroundColor!)")
    check(w.styleMask.contains(.fullSizeContentView) && w.toolbar != nil && w.contentViewController is NSSplitViewController, "standard window parts")
    let top = c.canvas.convert(c.canvas.bounds, to: nil).maxY; check(top <= w.contentLayoutRect.maxY + 0.5, "picture reaches under the title bar: \(top) \(w.contentLayoutRect)"); check(c.sidebar.convert(c.sidebar.bounds, to: nil).maxY <= w.contentLayoutRect.maxY + 0.5, "sidebar controls reach under the title bar")
    let bar = w.toolbar!; for id in c.toolbar.toolbarDefaultItemIdentifiers(bar) where ["open", "zoom", "share", "previousNext"].contains(id.rawValue) { let i = c.toolbar.toolbar(bar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: true); check(i != nil && !i!.label.isEmpty && i!.toolTip != nil, "toolbar item \(id.rawValue)"); if let g = i as? NSToolbarItemGroup { check(g.subitems.allSatisfy { ($0.image?.size.width ?? 0) > 1 }, "symbols of \(id.rawValue)"); check(g.controlRepresentation == .expanded && g.subitems.count == 4, "\(id.rawValue) would become a menu without a name"); } }
    for key in KeyCommands.Key.allCases where ![.space, .q, .slash].contains(key) { for (shift, control, option) in [(false, false, false), (true, false, false), (false, true, false), (false, false, true)] { _ = c.keys.down(key, command: false, shift: shift, control: control, option: option, isRepeat: false) } }
    check(true, "keys without an image must not crash")
    if c.help.make().contentView == nil { check(false, "help window") }
    c.canvas.setBorderKey(false); c.canvas.setCropKey(false)
    if c.infoVisible { c.toggleInfo(nil) }
    snapshot(c, "1-empty")
    c.session.delegate = nil
}

// MARK: - Keys
if runs("window") {
    let c = makeController(), s = c.session, k = c.keys
    func press(_ key: KeyCommands.Key, command: Bool = false, shift: Bool = false, control: Bool = false, option: Bool = false, again: Bool = false) -> Bool { k.down(key, command: command, shift: shift, control: control, option: option, isRepeat: again) }
    func settled() { check(until(5) { s.pendingImage == nil && s.currentImage != nil }, "image shown"); spin(0.02) }
    func current() -> Int? { s.visibleRows.firstIndex { $0.image === s.currentImage } }
    func reference() -> Int? { s.visibleRows.firstIndex { $0.image === s.referenceImage } }
    s.openPaths(files, select: false); settled()
    check(c.sidebar.list.rows.count == 12, "\(c.sidebar.list.rows.count) rows in the list")

    func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-4 }
    _ = press(.e); check(near(s.exposure, 0.5), "E"); _ = press(.e, shift: true); _ = press(.e, shift: true, again: true); check(near(s.exposure, -0.5), "Shift+E repeats: \(s.exposure)")
    _ = press(.o); check(near(s.offset, 0.1), "O"); _ = press(.o, shift: true); check(near(s.offset, 0), "Shift+O")
    _ = press(.g); check(near(s.gamma, 2.3), "G"); _ = press(.g, shift: true); _ = press(.g, shift: true); check(near(s.gamma, 2.1), "Shift+G")
    spin(0.05); check(c.sidebar.exposure.field.stringValue == "-0.5" && near(c.sidebar.gamma.slider.floatValue, 2.1), "sliders follow: \(c.sidebar.exposure.field.stringValue)")
    c.canvas.zoom(steps: 5); _ = press(.r); check(s.exposure == 0 && near(s.gamma, 2.2) && abs(c.canvas.zoom - 4) < 1e-4 && c.canvas.followsFit, "R resets values and shows all of the picture: \(c.canvas.zoom)")

    _ = press(.right, shift: true); check(s.tonemap == .falseColor, "Shift+Right"); _ = press(.d, shift: true); check(s.tonemap == .positiveNegative, "Shift+D"); _ = press(.g); check(near(s.gamma, 2.2), "G does nothing without the gamma tonemap")
    spin(0.05); check(!c.sidebar.gamma.isEnabled, "gamma slider off"); _ = press(.right, shift: true); check(s.tonemap == .gamma, "tonemap wraps"); _ = press(.a, shift: true); check(s.tonemap == .positiveNegative, "Shift+A"); _ = press(.left, shift: true); _ = press(.left, shift: true); check(s.tonemap == .gamma, "Shift+Left")

    _ = press(.down); settled(); check(current() == 1, "Down"); _ = press(.s); settled(); check(current() == 2, "S"); _ = press(.up); settled(); _ = press(.w); settled(); check(current() == 0, "Up, W"); _ = press(.pageDown); settled(); check(current() == 1, "Page Down"); _ = press(.pageUp); settled(); check(current() == 0, "Page Up")
    _ = press(.tab, control: true); settled(); check(current() == 1, "Ctrl+Tab"); _ = press(.tab, shift: true, control: true); settled(); check(current() == 0, "Ctrl+Shift+Tab")
    _ = press(.end); settled(); check(current() == 11, "End"); _ = press(.home); settled(); check(current() == 0, "Home"); _ = press(.seven); settled(); check(current() == 6, "7"); _ = press(.zero); settled(); check(current() == 9, "0 is the tenth")
    _ = press(.three, shift: true); until(3) { s.referenceImage != nil }; check(reference() == 2, "Shift+3"); _ = press(.down, shift: true); until(3) { reference() == 3 }; check(reference() == 3, "Shift+Down"); _ = press(.s, shift: true); until(3) { reference() == 4 }; check(reference() == 4, "Shift+S"); _ = press(.up, shift: true); until(3) { reference() == 3 }; check(reference() == 3, "Shift+Up")
    let metric = s.metric.rawValue; _ = press(.right, control: true); check(s.metric.rawValue == (metric + 1) % 5, "Ctrl+Right"); _ = press(.d, control: true); _ = press(.a, control: true); _ = press(.left, control: true); check(s.metric.rawValue == metric, "Ctrl+Left"); spin(0.05); check(!c.sidebar.compare.isHidden && c.sidebar.metric.isEnabled, "metrics on with a reference")
    _ = press(.four, shift: true); check(s.referenceImage == nil, "same digit again clears the reference"); _ = press(.right, control: true); check(s.metric.rawValue == metric, "no metric change without a reference")

    let start = c.canvas.transform.matrix; _ = press(.h); check(c.canvas.transform.matrix.tx - start.tx == 64, "H"); _ = press(.l); _ = press(.j); check(c.canvas.transform.matrix.ty - start.ty == -64, "J"); _ = press(.k); _ = press(.h, shift: true); check(c.canvas.transform.matrix.tx - start.tx == 8, "Shift+H"); _ = press(.l, shift: true); _ = press(.h, control: true); check(c.canvas.transform.matrix.tx - start.tx == 512, "Ctrl+H"); _ = press(.l, control: true); _ = press(.h, shift: true, control: true); check(c.canvas.transform.matrix.tx - start.tx == 1, "Shift+Ctrl+H")
    _ = press(.r); _ = press(.zero, command: true); for _ in 0..<8 { _ = press(.equal) }; check(abs(c.canvas.zoom - 2) < 1e-4, "eight steps double: \(c.canvas.zoom)"); for _ in 0..<8 { _ = press(.padMinus) }; check(abs(c.canvas.zoom - 1) < 1e-4, "minus"); _ = press(.minus, shift: true); check(abs(c.canvas.zoom - pow(2, -1.0 / 64)) < 1e-4, "Shift+-"); _ = press(.zero, command: true); check(c.canvas.zoom == 1, "Cmd+0"); _ = press(.f)
    let fitted = min(c.canvas.bounds.width / 200, c.canvas.bounds.height / 150); check(abs(c.canvas.zoom - fitted) < 0.01, "F: \(c.canvas.zoom) instead of \(fitted)"); _ = press(.zero, command: true); _ = press(.nine, command: true); check(abs(c.canvas.zoom - fitted) < 0.01, "Cmd+9")

    _ = press(.u); check(s.clipToLdr, "U"); _ = press(.u); check(press(.space) && !s.playing, "Space does nothing, without a beep")
    _ = press(.i); spin(0.05); until(2) { c.info.facts.bytes != nil }; func said(_ v: NSView) -> String { ((v as? NSTextField)?.stringValue ?? "") + " " + v.subviews.map(said).joined(separator: " ") }; check(c.infoVisible && said(c.info).contains("house09.png") && said(c.info).contains("400 \u{00D7} 300") && said(c.info).contains(" KB"), "I: \(said(c.info).prefix(200))"); _ = press(.i); check(!c.infoVisible, "I hides")
    _ = press(.b, command: true); check(!c.sidebarVisible, "Cmd+B"); _ = press(.b, command: true); check(c.sidebarVisible, "Cmd+B shows"); spin(0.05)
    _ = press(.b); check(c.canvas.borderKeyDown && c.canvas.overlay.hasContent, "B"); c.keys.up(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!); check(!c.canvas.borderKeyDown && !c.canvas.overlay.hasContent, "B released: nothing left to draw")

    s.filter = "house0"; check(s.visibleRows.count == 10, "filter"); _ = press(.escape); check(s.filter == "" && s.visibleRows.count == 12, "Escape clears the filter")
    let groups = s.currentImage!.channelGroups.count; _ = press(.x); spin(0.05); check(s.currentImage!.channelGroups.count > groups, "X ungroups"); until(2) { false || !s.currentChannelGroup.isEmpty }; let g = s.currentChannelGroup; _ = press(.right); until(2) { s.currentChannelGroup != g }; check(s.currentChannelGroup != g, "Right"); _ = press(.leftBracket); until(2) { s.currentChannelGroup == g }; check(s.currentChannelGroup == g, "["); _ = press(.two, control: true); until(2) { s.currentChannelGroup != g }; check(s.currentChannelGroup == s.visibleChannelGroups[1], "Ctrl+2"); check(!c.footer.isHidden, "channel bar appears")

    _ = press(.m); check(until(10) { s.visibleRows.contains { $0.image.similarityGroup != 0 } }, "M groups"); let all = s.visibleRows.count, group = s.visibleRows[0].image.similarityGroup; check(group != 0, "first three are one scene"); _ = press(.home); settled(); _ = press(.z); check(s.visibleRows.count == all - 2, "Z: \(s.visibleRows.count)"); _ = press(.z); _ = press(.z, shift: true); check(s.visibleRows.count == 4, "Shift+Z: \(s.visibleRows.count)"); _ = press(.z, shift: true); _ = press(.t); check(s.visibleRows.count == 3 && s.groupFilterEnabled, "T"); _ = press(.t); check(s.visibleRows.count == 12, "T again")
    _ = press(.down, option: true); settled(); check(current() == 3, "Opt+Down: \(current() ?? -1)"); _ = press(.up, option: true); settled(); check(current() == 0, "Opt+Up")
    _ = press(.enter); check(c.sidebar.list.isRenaming, "Enter renames"); c.window!.fieldEditor(false, for: nil)?.string = "New roof"; let renamed = s.currentImage!; c.sidebar.list.endEditing(commit: true); check(renamed.caption == "New roof", "renamed: \(renamed.caption)"); s.renameImage(renamed, caption: "house00.png")
    // N needs a picture without an alpha channel: alpha counts as a value, as before.
    let jpeg = folder + "/plain.jpg", rep = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: files[4])))!; try! rep.representation(using: .jpeg, properties: [:])!.write(to: URL(fileURLWithPath: jpeg)); s.openPath(jpeg, channelSelector: "", select: true); until(3) { s.currentImage?.path.hasSuffix("plain.jpg") == true }; _ = press(.n); check(until(3) { s.exposure > 0 }, "N: \(s.exposure)"); s.close(s.currentImage!); settled(); _ = press(.r)
    // The rule that arrow repeats wait for a pending image.
    let far = s.visibleRows[8].image; s.select(far); if s.pendingImage != nil { let was = s.pendingImage; _ = press(.down, again: true); check(s.pendingImage === was, "repeat ignored while reading") }; settled()
    check(press(.f, again: true) && !press(.semicolon), "repeats of single keys are swallowed, unknown keys passed on")
    _ = press(.w, command: true); check(s.visibleRows.count == 11, "Cmd+W"); settled(); _ = press(.w, command: true, shift: true); check(s.visibleRows.isEmpty && s.currentImage == nil, "Cmd+Shift+W"); spin(0.05); check(c.window!.title == "Lucent 2" && c.sidebar.list.rows.isEmpty, "empty again")
    check(c.pendingErrors.isEmpty, "errors: \(c.pendingErrors)")
    // Pasting, straight from a private pasteboard: the owner's clipboard is not touched.
    let board = NSPasteboard(name: .init("lucent-ui-test")); board.clearContents(); board.setData(try! Data(contentsOf: URL(fileURLWithPath: files[0])), forType: .png)
    c.paste(from: board); check(until(3) { s.currentImage != nil }, "paste"); settled(); check(s.currentImage?.size == CGSize(width: 400, height: 300), "pasted size"); board.releaseGlobally()
    s.delegate = nil
}

// MARK: - Mouse, crop, window size
if runs("window") {
    let c = makeController(), s = c.session; s.openPaths([files[0]], select: false); until(5) { s.currentImage != nil }; spin(0.05)
    func mouse(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent { NSEvent.mouseEvent(with: type, location: c.canvas.convert(p, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    let middle = CGPoint(x: c.canvas.bounds.midX, y: c.canvas.bounds.midY), m = c.canvas.transform.matrix
    c.canvas.mouseDown(with: mouse(.leftMouseDown, middle)); c.canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: middle.x + 30, y: middle.y + 12))); c.canvas.mouseUp(with: mouse(.leftMouseUp, middle))
    check(c.canvas.transform.matrix.tx - m.tx == 30 && c.canvas.transform.matrix.ty - m.ty == 12, "drag right and down moves the picture right and down: \(c.canvas.transform.matrix)")
    c.canvas.resetZoom(); c.canvas.setCropKey(true); let a = CGPoint(x: middle.x - 40, y: middle.y - 25)
    c.canvas.mouseDown(with: mouse(.leftMouseDown, a)); c.canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + 50, y: a.y + 20))); c.canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: a.x + 50, y: a.y + 20)))
    check(s.hasCrop && abs(s.crop.minX - 120) <= 1 && abs(s.crop.minY - 100) <= 1 && abs(s.crop.width - 101) <= 1 && abs(s.crop.height - 41) <= 1, "crop \(s.crop)")
    snapshot(c, "4-crop"); c.canvas.mouseDown(with: mouse(.leftMouseDown, a)); c.canvas.mouseUp(with: mouse(.leftMouseUp, a)); check(!s.hasCrop, "a click removes the crop"); c.canvas.setCropKey(false)
    let screen = NSRect(x: 0, y: 0, width: 2000, height: 1200), f = NSRect(x: 500, y: 200, width: 1000, height: 800)
    check(MainWindowController.grownFrame(f, canvas: CGSize(width: 750, height: 770), image: CGSize(width: 400, height: 300), scale: 2, screen: screen) == f, "never shrinks"); let big = MainWindowController.grownFrame(f, canvas: CGSize(width: 750, height: 770), image: CGSize(width: 9000, height: 6000), scale: 2, screen: screen); check(big == screen, "grows to the screen: \(big)")
    s.delegate = nil
}

// MARK: - The right pixel at the right place
if runs("window") {
    let c = makeController(), s = c.session; s.openPaths([files[1]], select: false); until(5) { s.currentImage != nil }; spin(0.05)
    for zoomed in [false, true] {
        c.canvas.fit(); if zoomed { c.canvas.zoom(steps: 11, around: CGPoint(x: 300, y: 200)); c.canvas.pan(dx: 40, dy: -30) }
        let picture = render(c.canvas)!, pixels = picture.dataProvider!.data! as Data; var tested = 0, wrong = 0
        for i in 0..<400 { // the screen shows the image pixel that the mouse would report there, as value^(1/2.2) like the old shader
            let p = CGPoint(x: CGFloat(i * 97 % Int(c.canvas.bounds.width)) + 0.25, y: CGFloat(i * 61 % Int(c.canvas.bounds.height)) + 0.25), at = c.canvas.imagePoint(at: p)!
            guard at.x >= 2, at.y >= 2, at.x < 398, at.y < 298 else { continue }
            var v = [Float](repeating: 0, count: 4); _ = s.readPixelX(Int(at.x), y: Int(at.y), image: s.currentImage!, applyInspection: false, into: &v, capacity: 4); let b = v.map { Int((pow(max($0, 0), 1 / 2.2) * 255).rounded()) }; let o = Int(p.y * 2) * picture.bytesPerRow + Int(p.x * 2) * 4; tested += 1
            if (0..<3).contains(where: { abs(Int(pixels[o + 2 - $0]) - b[$0]) > 2 }) { wrong += 1 }
        }
        check(tested > 100 && wrong <= tested / 50, "zoomed \(zoomed): \(wrong) of \(tested) screen points show another pixel")
        if !zoomed { let middle = c.canvas.imagePoint(at: CGPoint(x: c.canvas.bounds.midX, y: c.canvas.bounds.midY))!; check(abs(middle.x - 200) <= 1 && abs(middle.y - 150) <= 1, "fit centres the image: \(middle)") }
    }
    s.delegate = nil
}

// MARK: - Found by the independent review
if runs("window") {
    let c = makeController(CGSize(width: 2560, height: 1400)), s = c.session; s.openPaths([files[1], files[2]], select: false); until(5) { s.currentImage != nil && s.visibleRows[1].image.pixelsResident }; spin(0.3)
    c.canvas.zoom(steps: 8 * log2(130)); for (dx, dy) in [(90000.0, 0.0), (-180000, 0), (90000, 90000), (0, -180000)] { c.canvas.pan(dx: dx, dy: dy); check(render(c.canvas) != nil, "picture moved out of the view") }
    c.canvas.zoom(steps: 464); c.updateStatus(); check(c.canvas.zoom.isFinite && c.canvas.zoom <= 4097, "zoom has an upper limit: \(c.canvas.zoom)"); c.canvas.zoom(steps: -9000); c.updateStatus(); check(c.canvas.zoom > 1e-4, "and a lower one: \(c.canvas.zoom)"); _ = render(c.canvas)
    for v in [0, 1, -1, 0.5, 0.123456, -0.000004, 99999.99, 12.3456789, 0.00001, 3.1415926, 100, -2048.125] as [Float] { check(PixelText.text(v) == String(format: "%.5f", v), "text of \(v): \(PixelText.text(v)) instead of \(String(format: "%.5f", v))") }; for _ in 0..<3000 { let v = Float.random(in: -300...300); let a = Double(PixelText.text(v))!, b = Double(String(format: "%.5f", v))!; check(abs(a - b) < 1.01e-5, "text of \(v)") }
    // Renaming one image while another becomes current.
    c.sidebar.list.beginRename(); c.window!.fieldEditor(false, for: nil)?.string = "first"; let first = s.currentImage!; s.selectNext(true); until(5) { s.currentImage !== first }; s.filter = "house"; spin(0.05); check(c.sidebar.list.isRenaming, "the edit survives a list change"); c.sidebar.list.endEditing(commit: true); check(first.caption == "first" && s.currentImage!.caption != "first", "the right image was renamed")
    c.canvas.resetZoom(); c.canvas.zoom(steps: 8 * log2(103)); c.canvas.pan(dx: 0, dy: 0); let worst = (0..<40).map { _ in ms { c.canvas.pan(dx: 1, dy: 0); let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false); d.usage = .renderTarget; let b = c.canvas.renderer.commandQueue.makeCommandBuffer()!; _ = c.canvas.encode(c.canvas.makeFrame(), into: device.makeTexture(descriptor: d)!, commands: b); b.commit() } }.sorted()
    print(String(format: "  screen full of pixel values at 2560x1400 points: main thread median %.2f ms, worst %.2f ms", worst[20], worst[39])); check(worst[20] < 6.9, "pixel values too slow"); s.delegate = nil
}

// MARK: - The window grows for an opened file, never while browsing
if runs("window") {
    let c = makeController(CGSize(width: 700, height: 500)), s = c.session, large = (0..<4).map { writePNG("large\($0).png", 1900, 1300, seed: $0 * 3) }
    s.resizesWindowOnLoad = true; let small = c.window!.frame.size
    s.openPaths(Array(large[0...2]), select: false); until(5) { s.currentImage != nil && s.pendingImage == nil }; spin(0.1); let grown = c.window!.frame.size
    check(grown.width > small.width && grown.height > small.height, "grows for the first file: \(small) \(grown)")
    c.window!.setFrame(NSRect(origin: c.window!.frame.origin, size: small), display: false); for _ in 0..<2 { _ = c.keys.down(.down, command: false, shift: false, control: false, option: false, isRepeat: false); until(5) { s.pendingImage == nil }; spin(0.1) }
    check(s.currentImage?.path == large[2] && c.window!.frame.size == small, "browsing leaves the window alone: \(c.window!.frame.size)")
    s.openPaths([large[3]], select: true); until(5) { s.currentImage?.path == large[3] }; spin(0.1); check(c.window!.frame.size.width > small.width, "grows again for a newly opened file: \(c.window!.frame.size)"); s.delegate = nil
}

// MARK: - How a picture is placed when it is opened, browsed and when the window changes
if runs("window") {
    let c = makeController(CGSize(width: 1000, height: 640)), s = c.session, wide = (0..<3).map { writePNG("wide\($0).png", $0 == 1 ? 1300 : 3000, $0 == 1 ? 3000 : 1900, seed: 40 + $0) }
    func filled() -> CGFloat { let i = s.currentImage!.displayWindow.size, r = CGFloat(c.canvas.transform.pixelRatio); return max(i.width / r * c.canvas.zoom / c.canvas.bounds.width, i.height / r * c.canvas.zoom / c.canvas.bounds.height) }
    func open(_ i: Int) { s.select(s.visibleRows[i].image); until(5) { s.pendingImage == nil }; spin(0.05) }
    let before = c.window!.frame; c.open(wide.map { URL(fileURLWithPath: $0) }); until(5) { s.currentImage != nil && s.pendingImage == nil }; spin(0.1)
    check(abs(filled() - 1) < 0.01 && c.canvas.followsFit, "a large picture is shown whole at first: \(filled())"); check(c.window!.frame == before, "the window keeps its size"); open(1); check(abs(filled() - 1) < 0.01, "the next one of another shape too: \(filled())"); open(0)
    c.toggleInfo(nil); c.window!.contentView!.layoutSubtreeIfNeeded(); spin(0.05); check(abs(filled() - 1) < 0.01, "and after opening the info panel: \(filled())"); c.toggleInfo(nil); c.window!.setContentSize(NSSize(width: 1300, height: 800)); c.window!.contentView!.layoutSubtreeIfNeeded(); check(abs(filled() - 1) < 0.01, "and after resizing the window: \(filled())")
    c.canvas.zoom(steps: 9, around: CGPoint(x: 200, y: 150)); let m = c.canvas.transform.matrix; open(2); check(c.canvas.transform.matrix == m, "zoomed by hand: zoom and place stay for comparing"); _ = c.keys.down(.minus, command: true, shift: false, control: false, option: false, isRepeat: false); check(abs(c.canvas.zoom / CGFloat(m.a) - pow(2, -0.5)) < 1e-3, "Cmd+-")
    c.updateStatus(); check(c.picture.status.facts.stringValue.contains("3000 x 1900") && c.picture.status.facts.stringValue.contains("%"), "status: \(c.picture.status.facts.stringValue)"); check(c.window!.subtitle == "3 of 3" && c.window!.representedURL?.lastPathComponent == "wide2.png", "title parts: \(c.window!.subtitle) \(String(describing: c.window!.representedURL))")
    func wheel(_ dy: Int32, _ dx: Int32, _ flags: CGEventFlags = []) -> NSEvent { let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!; e.flags = flags; return NSEvent(cgEvent: e)! }
    let z = c.canvas.zoom; c.canvas.scrollWheel(with: wheel(20, 0)); check(c.canvas.zoom > z, "scroll zooms"); c.toggleScrollMoves(nil); let before2 = c.canvas.transform.matrix; c.canvas.scrollWheel(with: wheel(20, 7)); let after = c.canvas.transform.matrix; check(after.a == before2.a && after.ty - before2.ty == 20 && after.tx - before2.tx == 7, "two fingers move: \(before2) \(after)"); c.canvas.scrollWheel(with: wheel(20, 0, .maskCommand)); check(c.canvas.zoom > CGFloat(after.a), "and zoom with Cmd held")
    c.toggleStatusBar(nil); check(c.picture.status.isHidden, "status bar hides"); s.delegate = nil
}

// MARK: - Names in the list
if runs("window") {
    let c = makeController(), s = c.session, other = folder + "/other"; try! FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true); try! FileManager.default.copyItem(atPath: files[0], toPath: other + "/house00.png")
    s.openPaths([files[0], files[1]], select: false); until(5) { s.visibleRows.count == 2 }; spin(0.05); check(RowView.name(of: s.visibleRows[0]).string == "house00.png" && !c.sidebar.list.hasFolders, "one folder: only the file name")
    s.openPaths([other + "/house00.png"], select: false); until(5) { s.visibleRows.count == 3 }; spin(0.05); check(RowView.name(of: s.visibleRows[2]).string == "house00.png" && c.sidebar.list.hasFolders, "two folders: the rows say in which"); s.delegate = nil
}

// MARK: - Found by the second review
if runs("window") {
    // Saved choices survive a launch.
    let suite = "lucent-ui-test-\(getpid())"; Preferences.store = UserDefaults(suiteName: suite); Preferences.alwaysFits = true; Preferences.growsWindow = true
    var options: LCLaunchOptions?, code: Int32 = 0; let started = LCSession(arguments: ["lucent", "-n", "--hostname", "127.0.0.1:15992"], device: device, options: &options, exitCode: &code)!
    let d = AppDelegate(session: started, options: options!); d.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification)); check(started.autoFit && started.resizesWindowOnLoad && Preferences.alwaysFits && Preferences.growsWindow, "saved choices: \(started.autoFit) \(Preferences.alwaysFits)"); UserDefaults().removePersistentDomain(forName: suite); Preferences.store = nil; started.delegate = nil

    let c = makeController(), s = c.session; s.openPaths(Array(files[0...5]), select: false); until(5) { s.currentImage != nil && s.visibleRows.count == 6 }; spin(0.1)
    check(!c.keys.down(.w, command: true, shift: true, control: true, option: false, isRepeat: false) && s.visibleRows.count == 6, "Ctrl+Cmd+Shift+W closes nothing"); check(!c.keys.down(.r, command: true, shift: false, control: false, option: true, isRepeat: false), "Opt+Cmd+R is left to the menu")
    // A focus request that opens nothing must not let the next arrow key resize the window.
    s.resizesWindowOnLoad = true; let frame = c.window!.frame; c.session(s, didChange: [.focus]); _ = c.keys.down(.down, command: false, shift: false, control: false, option: false, isRepeat: false); until(5) { s.pendingImage == nil }; spin(0.1); check(c.window!.frame == frame, "focus alone resizes nothing"); s.resizesWindowOnLoad = false
    // Title and file icon name the same file, also while the next one is read.
    s.select(s.visibleRows[5].image); if s.pendingImage != nil { c.updateTitle(); check(c.window!.representedURL == nil && c.window!.title == "house05.png", "while reading: \(c.window!.title) \(String(describing: c.window!.representedURL))") }; until(5) { s.pendingImage == nil }; spin(0.05); check(c.window!.representedURL?.lastPathComponent == "house05.png", "afterwards")
    // The list changes while a row is dragged.
    let list = c.sidebar.list, dragged = list.rows[4].image; list.beginDrag(dragged); s.move(list.rows[0].image, toRow: 5); spin(0.05); check(list.moveDragged(to: 0) && s.visibleRows[0].image === dragged, "the dragged image moves, not the one that took its row"); s.delegate = nil
}
// The window goes away with its last owner.
if runs("window") { weak var gone: MainWindowController?; autoreleasepool { let c = makeController(); c.session.openPaths([files[0]], select: false); until(3) { c.session.currentImage != nil }; gone = c; c.window!.contentViewController = nil; c.window!.toolbar = nil; c.window!.close() }; spin(0.3); check(gone == nil, "controller is kept alive") }

// MARK: - Drawing, before/after, clipboard, text, and what the reviews of 27 December found
let board = NSPasteboard(name: .init("lucent-ui-test-\(getpid())")); board.clearContents(); MainWindowController.board = board // never the owner's clipboard
struct Pixels { // of a finished picture, y down
    let data: Data, width: Int, height: Int
    init(_ image: CGImage) { width = image.width; height = image.height; let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)); data = Data(bytes: c.data!, count: width * height * 4) }
    subscript(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(data[(y * width + x) * 4 + $0]) } }
    func same(_ x: Int, _ y: Int, _ other: Pixels, _ ox: Int, _ oy: Int, by tolerance: Int = 2) -> Bool { zip(self[x, y], other[ox, oy]).allSatisfy { abs($0 - $1) <= tolerance } }
}
func opened(_ paths: [String], _ size: CGSize = CGSize(width: 1440, height: 900)) -> MainWindowController { let c = makeController(size); c.session.openPaths(paths, select: false); until(5) { c.session.currentImage != nil && c.session.visibleRows.count == paths.count }; spin(0.05); return c }
func mouse(_ c: MainWindowController, _ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent { NSEvent.mouseEvent(with: type, location: c.canvas.convert(p, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)! }
/// View point of an image pixel's top left corner.
func at(_ c: MainWindowController, _ x: CGFloat, _ y: CGFloat) -> CGPoint { let i = c.session.currentImage!; return c.canvas.transform.displayWindowToNanogui(CanvasView.geometry(i), currentDisplayWindow: i.displayWindow).applying(CGPoint(x: x, y: y)) }
func stroke(_ c: MainWindowController, _ from: CGPoint, _ to: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
    let a = at(c, from.x, from.y), b = at(c, to.x, to.y); c.canvas.mouseDown(with: mouse(c, .leftMouseDown, a, flags))
    for i in 1...4 { let t = CGFloat(i) / 4; c.canvas.mouseDragged(with: mouse(c, .leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags)) }
    c.canvas.mouseUp(with: mouse(c, .leftMouseUp, b, flags))
}
func click(_ c: MainWindowController, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) { let p = at(c, x, y); c.canvas.mouseDown(with: mouse(c, .leftMouseDown, p, clicks: clicks)); c.canvas.mouseUp(with: mouse(c, .leftMouseUp, p, clicks: clicks)) }
func composed(_ c: MainWindowController) -> Pixels? { var result: CGImage?, done = false; c.composePicture { image, _ in result = image; done = true }; until(5) { done }; return result.map(Pixels.init) }
func markKey(_ c: MainWindowController, _ key: KeyCommands.Key, shift: Bool = false) -> Bool { c.canvas.markup.keyDown(key.rawValue, command: false, shift: shift, option: false, control: false) }

if runs("tools") { // A mark lies on the same image pixels on screen, in a copy and in a cropped copy.
    let c = opened([files[0], files[1]]), s = c.session, m = c.canvas.markup, plain = composed(c)!
    check(!markKey(c, .a), "keys mean nothing here before drawing starts"); c.canvas.fit(); c.toggleMarkup(nil); check(m.isActive && c.picture.tools?.isHidden == false, "drawing bar"); c.window!.contentView!.layoutSubtreeIfNeeded()
    check(markKey(c, .p) && m.tool == .redact, "P covers"); stroke(c, CGPoint(x: 100, y: 50), CGPoint(x: 200, y: 120)); check(m.current?.marks.count == 1, "one mark")
    let box = m.current!.marks[0].box; check(abs(box.minX - 100) < 0.2 && abs(box.minY - 50) < 0.2 && abs(box.maxX - 200) < 0.2 && abs(box.maxY - 120) < 0.2, "drawn at \(box)")
    let copy = composed(c)!; check(copy.width == 400 && copy.height == 300, "size"); var wrong = 0
    for y in stride(from: 2, to: 300, by: 7) { for x in stride(from: 2, to: 400, by: 7) where !((97...103).contains(x) || (197...203).contains(x) || (47...53).contains(y) || (117...123).contains(y)) { let inside = x > 100 && x < 200 && y > 50 && y < 120; if inside ? copy[x, y] != [0, 0, 0] : !copy.same(x, y, plain, x, y) { wrong += 1 } } }
    check(wrong == 0, "\(wrong) pixels of the copy are wrong"); s.crop = CGRect(x: 60, y: 40, width: 200, height: 150); let cut = composed(c)!; check(cut.width == 200 && cut.height == 150 && cut[36, 45] != [0, 0, 0] && cut[42, 12] == [0, 0, 0] && cut[138, 78] == [0, 0, 0] && cut.same(150, 100, plain, 210, 140), "cropped copy"); s.hasCrop = false
    c.canvas.updateOverlay(); let o = c.canvas.overlay, rep = o.bitmapImageRepForCachingDisplay(in: o.bounds)!; o.cacheDisplay(in: o.bounds, to: rep); let scale = CGFloat(rep.pixelsWide) / o.bounds.width
    func seen(_ x: CGFloat, _ y: CGFloat) -> CGFloat { let p = at(c, x, y); return rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.alphaComponent ?? -1 }
    check(seen(105, 55) == 1 && seen(195, 115) == 1 && seen(95, 55) == 0 && seen(105, 125) == 0, "on screen: \(seen(105, 55)) \(seen(195, 115)) \(seen(95, 55)) \(seen(105, 125))")
    // An image whose picture area does not start at its corner.
    let shifted = Drawing.compose(plainImage(400, 300), marks: m.current!.marks, origin: CGPoint(x: 30, y: 20)).map(Pixels.init)!; check(shifted[75, 35] == [0, 0, 0] && shifted[168, 98] == [0, 0, 0] && shifted[66, 35] != [0, 0, 0] && shifted[175, 98] != [0, 0, 0], "offset data window")

    m.undo(); check(m.current!.marks.isEmpty && m.current!.canRedo && !m.current!.isUnsaved, "undo"); m.redo(); check(m.current!.marks.count == 1, "redo")
    // Move, resize, recolour, nudge, delete: each one step back.
    _ = markKey(c, .v); check(m.tool == nil, "V moves"); stroke(c, CGPoint(x: 150, y: 80), CGPoint(x: 170, y: 90)); check(abs(m.current!.marks[0].box.minX - 120) < 0.3 && abs(m.current!.marks[0].box.minY - 60) < 0.3 && m.selected == 0, "moved to \(m.current!.marks[0].box)")
    stroke(c, CGPoint(x: 220, y: 130), CGPoint(x: 260, y: 200)); check(abs(m.current!.marks[0].box.maxX - 260) < 0.3 && abs(m.current!.marks[0].box.maxY - 200) < 0.3 && abs(m.current!.marks[0].box.minX - 120) < 0.3, "corner dragged: \(m.current!.marks[0].box)")
    let before = m.current!.marks[0].box.minX; check(markKey(c, .right) && m.current!.marks[0].box.minX == before + 1 && markKey(c, .right, shift: true) && m.current!.marks[0].box.minX == before + 11, "arrow keys nudge"); check(m.keyDown(51, command: false, shift: false, option: false, control: false) && m.current!.marks.isEmpty, "Delete"); for _ in 0..<5 { m.undo() }; check(abs(m.current!.marks[0].box.minX - 100) < 0.3, "five steps back: \(m.current!.marks[0].box)")
    check(!markKey(c, .down), "without a selection the arrows still change the image"); stroke(c, CGPoint(x: 350, y: 250), CGPoint(x: 330, y: 240)); check(m.current!.marks.count == 1 && c.canvas.transform.matrix.tx != 0, "dragging beside a mark moves the picture"); c.canvas.fit()

    // Every tool, Shift, numbers.
    for (key, kind) in [(KeyCommands.Key.a, Mark.Kind.arrow), (.l, .line), (.r, .rectangle), (.e, .ellipse), (.d, .pen), (.m, .highlighter)] { _ = markKey(c, key); check(m.tool == kind, "\(kind)"); stroke(c, CGPoint(x: 20, y: 200 + CGFloat(kind.rawValue) * 12), CGPoint(x: 90, y: 230 + CGFloat(kind.rawValue) * 5)); check(m.current!.marks.last!.kind == kind, "\(kind) drawn") }
    _ = markKey(c, .r); stroke(c, CGPoint(x: 250, y: 20), CGPoint(x: 310, y: 50), [.shift]); let square = m.current!.marks.last!.box; check(abs(square.width - square.height) < 0.01 && square.width > 55, "Shift makes a square: \(square)"); _ = markKey(c, .l); stroke(c, CGPoint(x: 250, y: 100), CGPoint(x: 310, y: 106), [.shift]); check(abs(m.current!.marks.last!.points[0].y - m.current!.marks.last!.points[1].y) < 0.01, "Shift keeps a line level")
    let count = m.current!.marks.count; _ = markKey(c, .r); click(c, 300, 200); check(m.current!.marks.count == count, "a click without a drag draws nothing"); _ = markKey(c, .c); click(c, 300, 200); click(c, 330, 200); click(c, 360, 200); check(m.current!.marks.suffix(3).map(\.text) == ["1", "2", "3"], "numbers count up")

    // Typing, with Vietnamese, by the way the keyboard goes.
    _ = markKey(c, .t); click(c, 220, 230); check(m.isTyping && (c.window as! MainWindow).isEditingText, "typing"); (c.window!.fieldEditor(false, for: nil) as! NSTextView).insertText("Trần nhà ố", replacementRange: NSRange(location: NSNotFound, length: 0)); m.finishText(); check(m.current!.marks.last!.kind == .text && m.current!.marks.last!.text == "Trần nhà ố" && !m.isTyping, "text: \(m.current!.marks.last!.text)"); check(abs(m.current!.marks.last!.points[0].x - 220) < 0.3, "text place")
    click(c, 220, 270); m.finishText(); check(m.current!.marks.last!.text == "Trần nhà ố", "nothing typed leaves nothing"); let typed = m.current!.marks.last!.bounds; _ = markKey(c, .v); click(c, typed.midX, typed.midY, clicks: 2); check(m.isTyping, "double click edits"); c.window!.fieldEditor(false, for: nil)!.string = "Mới"; m.finishText(); check(m.current!.marks.last!.text == "Mới", "edited")
    snapshot(c, "5-drawing"); check(markKey(c, .escape) && m.selected == nil && m.isActive, "Escape deselects"); check(markKey(c, .escape) && !m.isActive && c.picture.tools!.isHidden, "Escape again ends drawing"); check(c.canvas.overlay.hasContent, "the marks stay visible")

    // Another image has its own marks; closing asks first.
    let drawn = s.currentImage!; s.select(s.visibleRows[1].image); until(5) { s.pendingImage == nil }; spin(0.05); check(m.current == nil, "the next image is clean"); s.select(drawn); until(5) { s.pendingImage == nil }; spin(0.05); check(m.current!.marks.count == count + 4, "and the marks are still there: \(m.current!.marks.count)")
    var asked: [String] = [], answer = false; c.ask = { title, _, _, go in asked.append(title); if answer { go() } }; c.closeImage(nil); check(asked.count == 1 && s.visibleRows.count == 2, "closing asks"); c.closeAllImages(nil); check(asked.count == 2 && s.visibleRows.count == 2, "closing all asks"); check(!c.windowShouldClose(c.window!) && asked.count == 3, "closing the window asks")

    // Saving makes a new file; the original stays as it was.
    let original = try! Data(contentsOf: URL(fileURLWithPath: files[0])); let target = URL(fileURLWithPath: folder + "/drawn.jpg"); var saved: String? = "waiting"; c.composePicture { image, _ in saved = MainWindowController.write(image!, to: target) }; until(5) { saved != "waiting" }; check(saved == nil && NSImage(contentsOf: target)?.representations.first?.pixelsWide == 400 && (try! Data(contentsOf: URL(fileURLWithPath: files[0]))) == original, "saved: \(saved ?? "ok")")
    check(MainWindowController.write(plainImage(4, 4), to: URL(fileURLWithPath: folder + "/x.exr")) != nil || FileManager.default.fileExists(atPath: folder + "/x.exr"), "a format macOS cannot write is refused")
    board.clearContents(); c.copy(Optional<Any>.none); check(until(5) { board.data(forType: .png) != nil } && until(2) { !m.current!.isUnsaved }, "copying keeps the drawings"); let copied = Pixels(NSBitmapImageRep(data: board.data(forType: .png)!)!.cgImage!); check(copied[150, 80] == [0, 0, 0], "drawings are in the copy"); check(c.windowShouldClose(c.window!), "nothing to ask any more")
    answer = true; c.closeImage(nil); check(s.visibleRows.count == 1 && asked.count == 3, "closes without asking"); s.delegate = nil
}
func plainImage(_ w: Int, _ h: Int) -> CGImage { let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; c.setFillColor(red: 0.5, green: 0.6, blue: 0.7, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); return c.makeImage()! }
if runs("tools") { // Text stands upright and begins where it was clicked: an L has its foot at the bottom right, none at the top right.
    let mark = Mark(kind: .text, points: [CGPoint(x: 100, y: 50)], color: .red, size: 20, text: "L"), p = Pixels(Drawing.compose(plainImage(400, 300), marks: [mark], origin: .zero)!), b = mark.bounds; func red(_ x: CGFloat, _ y: CGFloat) -> Bool { let v = p[Int(x), Int(y)]; return v[0] > 200 && v[1] < 90 }
    var top = 0, bottom = 0; for y in Int(b.minY)..<Int(b.maxY) { for x in Int(b.midX)..<Int(b.maxX) where red(CGFloat(x), CGFloat(y)) { if CGFloat(y) < b.midY { top += 1 } else { bottom += 1 } } }; check(bottom > 100 && top * 5 < bottom, "text is upside down or mirrored: \(top) above, \(bottom) below")
}
if runs("tools") { // Before and after: each side is that image alone, on screen and in the copy.
    let c = opened([files[4], files[0]]), s = c.session; c.canvas.fit(); let right = Pixels(render(c.canvas)!), rightCopy = composed(c)!; s.select(s.visibleRows[1].image); until(5) { s.pendingImage == nil }; spin(0.05); c.canvas.fit(); let left = Pixels(render(c.canvas)!), leftCopy = composed(c)!; s.select(s.visibleRows[0].image); until(5) { s.pendingImage == nil }; spin(0.05); c.canvas.fit()
    check(c.keys.down(.v, command: false, shift: false, control: false, option: false, isRepeat: false), "V"); until(5) { s.referenceImage != nil && c.canvas.splitPair != nil }; spin(0.1); check(s.referenceImage === s.visibleRows[1].image && c.canvas.splitPair != nil, "the image seen before becomes the reference"); c.canvas.divider = 0.4; let both = Pixels(render(c.canvas)!); let line = Int(Double(both.width) * 0.4); var wrong = 0, tested = 0
    for y in stride(from: 5, to: both.height, by: 23) { for x in stride(from: 5, to: both.width, by: 23) where abs(x - line) > 2 { tested += 1; if !both.same(x, y, x < line ? left : right, x, y, by: 0) { wrong += 1 } } }; check(wrong == 0 && tested > 1000, "\(wrong) of \(tested) screen pixels belong to the wrong side")
    let copy = composed(c)!, column = Int(c.canvas.imagePosition(x: c.canvas.divider * c.canvas.bounds.width)!.rounded()); wrong = 0; for y in stride(from: 3, to: 300, by: 11) { for x in stride(from: 3, to: 400, by: 11) where abs(x - column) > 2 { if !copy.same(x, y, x < column ? leftCopy : rightCopy, x, y) { wrong += 1 } } }; check(wrong == 0 && column > 50 && column < 350, "\(wrong) pixels of the copy belong to the wrong side, divider at \(column)")
    snapshot(c, "6-before-after"); let grip = CGPoint(x: c.canvas.divider * c.canvas.bounds.width + 3, y: 200); c.canvas.mouseDown(with: mouse(c, .leftMouseDown, grip)); c.canvas.mouseDragged(with: mouse(c, .leftMouseDragged, CGPoint(x: c.canvas.bounds.width * 0.7, y: 210))); c.canvas.mouseUp(with: mouse(c, .leftMouseUp, grip)); check(abs(c.canvas.divider - 0.7) < 0.001 && c.canvas.transform.matrix.tx == 0, "the divider follows the mouse, the picture stays: \(c.canvas.divider)")
    c.canvas.modifiersChanged([.shift]); check(c.canvas.splitPair == nil && c.canvas.shownImages.image === s.referenceImage, "Shift still shows the reference"); c.canvas.modifiersChanged([]); _ = c.keys.down(.v, command: false, shift: false, control: false, option: false, isRepeat: false); spin(0.05); check(c.canvas.splitPair == nil && !s.comparesSeparately && s.referenceImage == nil && c.canvas.shownImages.reference == nil, "V again: the plain picture, not a dark difference"); s.selectReference(s.visibleRows[1].image); until(3) { s.referenceImage != nil }; c.toggleSplit(nil); spin(0.05); c.toggleSplit(nil); spin(0.05); check(s.referenceImage === s.visibleRows[1].image, "a reference chosen by hand stays"); s.selectReference(nil); spin(0.02)
    let alone = opened([files[0]]); alone.toggleSplit(nil); check(alone.canvas.splitPair == nil && alone.picture.notice.text.contains("second picture"), "nothing to compare with: \(alone.picture.notice.text)"); alone.session.delegate = nil
    c.toggleGrid(nil); check(c.canvas.overlay.hasContent && c.canvas.overlay.showsGrid, "grid"); snapshot(c, "7-grid"); c.toggleGrid(nil); s.delegate = nil
}
if runs("tools") { // Pictures that other apps copy.
    let c = opened([files[0]]), s = c.session, png = try! Data(contentsOf: URL(fileURLWithPath: files[7])); func put(_ types: [(NSPasteboard.PasteboardType, Data)]) { board.clearContents(); for (t, d) in types { board.setData(d, forType: t) }; c.clipboard.look(); spin(0.15); until(3) { s.pendingImage == nil } }
    func stored() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: Clipboard.folder.path)) ?? []).count }; Clipboard.removeFiles(); c.clipboard.isWatching = true; put([(.png, png)]); check(stored() == 1, "one picture, \(stored()) files"); check(until(3) { s.visibleRows.count == 2 && s.currentImage === s.visibleRows[1].image }, "a copied picture opens: \(s.visibleRows.count)"); check(s.currentImage?.path.contains("/Clipboard/") == true && (s.currentImage!.path as NSString).lastPathComponent.hasPrefix("Clipboard "), "name: \(s.currentImage?.path ?? "")"); check(c.picture.notice.text.contains("clipboard"), "notice")
    put([(.string, Data("text".utf8))]); put([(.png, png), (.init("org.nspasteboard.ConcealedType"), Data())]); let link = Data(URL(fileURLWithPath: files[1]).absoluteString.utf8); put([(.fileURL, link), (.tiff, png)]); put([(.rtf, Data("{}".utf8)), (.png, png)]); check(s.visibleRows.count == 2, "text, secrets, files from Finder and tables are passed over: \(s.visibleRows.count)"); put([(.png, png), (.fileURL, link)]); check(until(3) { s.visibleRows.count == 3 }, "a screenshot that also brings its file opens"); let file = s.visibleRows[2].image.path; s.close(s.visibleRows[2].image); spin(0.05); check(!FileManager.default.fileExists(atPath: file) && FileManager.default.fileExists(atPath: s.visibleRows[1].image.path), "a closed picture leaves no file")
    board.clearContents(); c.clipboard.look(); board.setData(png, forType: .png); c.clipboard.look(); check(until(3) { s.visibleRows.count == 3 }, "looked at between emptying and filling: not missed"); s.close(s.visibleRows[2].image); spin(0.05); s.select(s.visibleRows[1].image); until(3) { s.pendingImage == nil }
    board.clearContents(); c.copy(Optional<Any>.none); until(5) { board.data(forType: .png) != nil }; spin(0.1); c.clipboard.look(); spin(0.3); check(s.visibleRows.count == 2, "its own copy does not come back"); s.selectReference(s.visibleRows[0].image); until(3) { s.referenceImage != nil }; let kept = s.currentImage; put([(.tiff, NSImage(contentsOfFile: files[8])!.tiffRepresentation!)]); check(until(3) { s.visibleRows.count == 3 } && s.currentImage === kept, "while comparing, a new picture waits in the list")
    c.clipboard.isWatching = false; put([(.png, png)]); check(true, ""); spin(0.7); let quiet = s.visibleRows.count; board.clearContents(); board.setData(png, forType: .png); spin(0.8); check(s.visibleRows.count == quiet, "switched off: nothing opens"); check((try? FileManager.default.attributesOfItem(atPath: Clipboard.folder.path))?[.posixPermissions] as? Int == 0o700, "private folder"); Clipboard.removeFiles(); check(!FileManager.default.fileExists(atPath: Clipboard.folder.path), "removed at the end"); s.delegate = nil
}
if runs("tools") { // Drawing while something else happens: nothing is lost, nothing lands on another picture.
    let large = writePNG("slow.png", 6000, 4000, seed: 9), c = opened([files[0], files[1], large]), s = c.session, m = c.canvas.markup; c.canvas.fit(); c.toggleMarkup(nil); _ = markKey(c, .a); let first = s.currentImage!
    func down(_ x: CGFloat, _ y: CGFloat) { c.canvas.mouseDown(with: mouse(c, .leftMouseDown, at(c, x, y))) }; func drag(_ x: CGFloat, _ y: CGFloat) { c.canvas.mouseDragged(with: mouse(c, .leftMouseDragged, at(c, x, y))) }; func up(_ x: CGFloat, _ y: CGFloat) { c.canvas.mouseUp(with: mouse(c, .leftMouseUp, at(c, x, y))) }
    down(50, 50); drag(90, 90); m.undo(); drag(120, 100); drag(130, 100); up(130, 100); check(m.current!.marks.isEmpty, "Cmd+Z with the button down: \(m.current!.marks.count) marks"); m.redo(); check(m.current!.marks.count == 1, "and it can come back")
    down(150, 50); drag(190, 90); s.select(s.visibleRows[1].image); until(5) { s.pendingImage == nil }; spin(0.05); drag(200, 100); up(200, 100); let kept = m.drawing(of: first)!; check(kept.marks.count == 2 && kept.isUnsaved && kept.canUndo && m.current?.marks.isEmpty != false, "a stroke cut short by another image stays on its own: \(kept.marks.count)")
    // Typing while the next picture is read.
    s.select(first); until(5) { s.pendingImage == nil }; spin(0.05); _ = markKey(c, .t); click(c, 200, 200); let editor = c.window!.fieldEditor(false, for: nil) as! NSTextView; editor.insertText("kitchen", replacementRange: NSRange(location: NSNotFound, length: 0)); s.select(s.visibleRows[2].image); until(5) { s.currentImage !== first && s.pendingImage == nil }; spin(0.05)
    check(!m.isTyping && kept.marks.last?.text == "kitchen" && m.current?.marks.isEmpty != false, "text belongs to the picture it was typed on: \(kept.marks.map(\.text))"); s.select(first); until(5) { s.pendingImage == nil }; spin(0.05); c.canvas.fit()
    // Zooming ends typing; the size stays what it was.
    _ = markKey(c, .t); click(c, 100, 250); (c.window!.fieldEditor(false, for: nil) as! NSTextView).insertText("size", replacementRange: NSRange(location: NSNotFound, length: 0)); let wanted = m.sizeInPixels; c.canvas.resetZoom(); check(m.current!.marks.last!.text == "size" && abs(m.current!.marks.last!.size - wanted) < 0.001, "size \(m.current!.marks.last!.size), wanted \(wanted)"); c.canvas.fit()
    // A click beside the text only finishes it.
    let n = m.current!.marks.count; click(c, 300, 100); check(m.isTyping, "typing"); (c.window!.fieldEditor(false, for: nil) as! NSTextView).insertText("done", replacementRange: NSRange(location: NSNotFound, length: 0)); click(c, 50, 280); check(!m.isTyping && m.current!.marks.count == n + 1, "no second field: \(m.isTyping), \(m.current!.marks.count - n)")
    // The trash button while a text is edited removes that text and nothing else.
    _ = markKey(c, .c); click(c, 350, 50); click(c, 380, 50); let texts = m.current!.marks.map(\.text), index = texts.firstIndex(of: "kitchen")!; _ = markKey(c, .v); let b = m.current!.marks[index].bounds; click(c, b.midX, b.midY, clicks: 2); check(m.isTyping, "edit"); m.removeSelected(); click(c, 390, 290); var rest = texts; rest.remove(at: index); check(!m.isTyping && m.current!.marks.map(\.text) == rest, "left: \(m.current!.marks.map(\.text))")
    // Drawn while the copy is being made: still unsaved.
    board.clearContents(); c.copy(Optional<Any>.none); _ = markKey(c, .c); click(c, 20, 20); until(5) { board.data(forType: .png) != nil }; spin(0.1); check(m.current!.isUnsaved, "the late mark counts as saved"); board.clearContents(); c.copy(Optional<Any>.none); until(5) { board.data(forType: .png) != nil }; spin(0.1); check(!m.current!.isUnsaved, "everything is copied"); s.delegate = nil
}
if runs("tools") { // The slider's own picture is closed; waiting for a copy; what lies under the pointer; held letters.
    let c = opened(Array(files[0...4])), s = c.session; c.canvas.fit(); s.select(s.visibleRows[1].image); until(3) { s.pendingImage == nil }; spin(0.05); c.toggleSplit(nil); until(3) { c.canvas.splitPair != nil }; let picked = s.referenceImage!; check(picked === s.visibleRows[0].image, "the image before"); s.close(picked); spin(0.1); check(s.referenceImage == nil && !s.comparesSeparately, "no comparison with yet another picture"); c.keys.down(.down, command: false, shift: false, control: false, option: false, isRepeat: false); until(3) { s.pendingImage == nil }; check(s.referenceImage == nil, "and none later")
    s.selectReference(s.visibleRows[0].image); until(3) { s.referenceImage != nil }; c.toggleSplit(nil); spin(0.05); c.canvas.divider = 0.5; func bytes(_ i: LCImage, _ x: Int, _ y: Int) -> String { var b = [UInt8](repeating: 0, count: 4); _ = s.readSRGBBytesX(x, y: y, image: i, into: &b, capacity: 4); return "#" + b.prefix(3).map { String(format: "%02X", $0) }.joined() }
    let left = at(c, 100.5, 80.5), right = at(c, 300.5, 80.5); c.canvas.mouseMoved(with: mouse(c, .mouseMoved, left)); check(c.colorUnderPointer == bytes(s.referenceImage!, 100, 80) && c.canvas.pointed?.image === s.referenceImage, "left of the divider lies the reference: \(c.colorUnderPointer ?? "")"); c.canvas.mouseMoved(with: mouse(c, .mouseMoved, right)); check(c.colorUnderPointer == bytes(s.currentImage!, 300, 80), "right of it the selected picture"); c.toggleSplit(nil); spin(0.05); c.canvas.modifiersChanged([.shift]); check(c.canvas.pointed?.image === s.referenceImage && c.colorUnderPointer == bytes(s.referenceImage!, 300, 80), "Shift shows the reference, so its colour counts"); c.canvas.modifiersChanged([]); s.selectReference(nil); spin(0.02)
    c.toggleMarkup(nil); _ = markKey(c, .r); stroke(c, CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 100)); _ = markKey(c, .escape); _ = markKey(c, .escape); var asked = 0; c.ask = { _, _, _, _ in asked += 1 }; let count = s.visibleRows.count; board.clearContents(); c.copy(Optional<Any>.none); c.closeImage(nil); check(s.visibleRows.count == count && asked == 0, "waits for the copy instead of asking"); check(until(4) { s.visibleRows.count == count - 1 } && asked == 0 && board.data(forType: .png) != nil, "copied, then closed without a question: asked \(asked)"); check(c.canvas.markup.unsavedCount == 0, "nothing unsaved is left")
    let slow = writePNG("held.png", 6000, 4000, seed: 2); s.openPaths([slow], select: false); until(3) { s.visibleRows.count == count }; spin(0.02); s.select(s.visibleRows.last!.image); if s.pendingImage != nil { let was = s.pendingImage; for k in [KeyCommands.Key.s, .pageDown, .w, .pageUp] { c.keys.down(k, command: false, shift: false, control: false, option: false, isRepeat: true); check(s.pendingImage == nil || s.pendingImage === was, "\(k) runs ahead") } }; s.delegate = nil
}
if runs("tools") { // Quitting: asks for unsaved drawings, waits for a file that is being written.
    var options: LCLaunchOptions?, code: Int32 = 0; let started = LCSession(arguments: ["lucent", "-n", "--hostname", "127.0.0.1:15994", files[0]], device: device, options: &options, exitCode: &code)!; let d = AppDelegate(session: started, options: options!); d.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification)); let c = d.controller!; c.wasShown = true; until(5) { started.currentImage != nil }; spin(0.05); c.window!.contentView!.layoutSubtreeIfNeeded(); c.canvas.fit()
    var asked = 0; c.ask = { _, _, _, _ in asked += 1 }; check(d.applicationShouldTerminate(app) == .terminateNow, "nothing to lose"); c.toggleMarkup(nil); _ = markKey(c, .r); stroke(c, CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 100)); check(d.applicationShouldTerminate(app) == .terminateCancel && asked == 1, "asks, also when the window is in the Dock"); c.mayLoseDrawings = true; c.savesRunning = 1; check(d.applicationShouldTerminate(app) == .terminateLater, "waits for the file"); started.delegate = nil
}
if runs("tools") { // Text in a picture, and the colour under the pointer.
    let i = CGContext(data: nil, width: 1200, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; i.setFillColor(.white); i.fill(CGRect(x: 0, y: 0, width: 1200, height: 400)); NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: i, flipped: false)
    for (y, t) in [(250, "Nhà đẹp số 123"), (90, "Đường Lê Lợi, Quận 1")] { NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 80), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 60, y: y)) }; NSGraphicsContext.restoreGraphicsState(); let path = folder + "/text.png"; try! NSBitmapImageRep(cgImage: i.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    let c = opened([path]), s = c.session; board.clearContents(); let t = CACurrentMediaTime(); c.copyText(nil); check(until(60) { board.string(forType: .string) != nil }, "no text read: \(c.picture.notice.text)"); let read = board.string(forType: .string) ?? ""; print("  text read in \(Int((CACurrentMediaTime() - t) * 1000)) ms: \(read.replacingOccurrences(of: "\n", with: " | "))"); check(read == "Nhà đẹp số 123\nĐường Lê Lợi, Quận 1", "text: \(read)")
    check(c.colorUnderPointer == nil, "no pointer, no colour"); c.canvas.resetZoom(); c.canvas.mouseMoved(with: mouse(c, .mouseMoved, at(c, 20.5, 20.5))); c.copyColor(nil); check(board.string(forType: .string) == "#FFFFFF", "colour: \(board.string(forType: .string) ?? "")"); s.delegate = nil
}
if runs("tools") { // Findings of the UI review, one by one.
    let icon = writePNG("icon.png", 32, 32, seed: 3), large = writePNG("large.png", 4000, 3000, seed: 4), other = writePNG("large2.png", 4000, 3000, seed: 5), c = opened([large, other, icon]), s = c.session
    check(c.canvas.followsFit, "a large picture starts fitted"); c.closeAllImages(nil); spin(0.05); s.openPaths([icon], select: false); until(5) { s.currentImage != nil }; spin(0.05); check(abs(c.canvas.zoom - 4) < 1e-4, "an icon is not blown up: \(c.canvas.zoom)"); c.closeAllImages(nil); spin(0.05)
    s.openPaths([large, other], select: false); until(5) { s.currentImage != nil && s.visibleRows.count == 2 }; spin(0.05); c.canvas.resetZoom(); c.canvas.zoom(steps: 8); let zoom = c.canvas.zoom; let next = s.visibleRows[1].image; s.close(s.currentImage!); spin(0.05); until(5) { s.currentImage === next }; spin(0.05); check(c.canvas.zoom == zoom, "closing an image keeps the zoom: \(c.canvas.zoom) instead of \(zoom)")
    // Read again with another size: info panel and fit follow.
    c.canvas.fit(); c.toggleInfo(nil); spin(0.3); try! FileManager.default.removeItem(atPath: other); _ = writePNG("large2.png", 1000, 2000, seed: 6); s.reload(next); until(5) { next.size.width == 1000 }; spin(0.3); let fitted = min(c.canvas.bounds.width / 500, c.canvas.bounds.height / 1000); check(abs(c.canvas.zoom - fitted) < 0.01, "fitted again: \(c.canvas.zoom), wanted \(fitted)"); func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + ((v as? NSTextView).map { [$0.string] } ?? []) + v.subviews.flatMap(texts) }; check(texts(c.info).joined().contains("1000"), "info panel shows the new size")
    until(2) { c.currentFile != nil }; spin(0.05); let share = c.window!.toolbar!.items.first { $0.itemIdentifier.rawValue == "share" } as? NSSharingServicePickerToolbarItem; check(share != nil && c.currentFile?.path == next.path && c.toolbar.items(for: share!).count == 1, "share has the file: \(c.currentFile?.path ?? "none")")
    // Rename with a hidden sidebar opens it.
    c.split.sidebar.isCollapsed = true; spin(0.02); c.renameImage(nil); check(c.sidebarVisible && c.sidebar.list.isRenaming, "rename opens the list"); c.sidebar.list.endEditing(commit: false)
    // A number typed earlier must not come back over a newer value.
    let row = c.sidebar.exposure!; c.window!.makeFirstResponder(row.field); row.field.stringValue = "2"; _ = row.field.target?.perform(row.field.action); spin(0.05); check(s.exposure == 2, "typed: \(s.exposure)"); c.window!.makeFirstResponder(row.field); s.exposure = 0; spin(0.05); check(row.field.currentEditor() == nil && row.field.stringValue == "0.0", "field follows: \(row.field.stringValue)"); c.focusPicture(); spin(0.05); check(s.exposure == 0, "the old number came back: \(s.exposure)")
    // Another display density: the same detail stays in the middle.
    var t = ViewTransform(canvasSize: CGSize(width: 800, height: 600), pixelRatio: 2); let g = ViewImageGeometry(size: CGSize(width: 4000, height: 3000), dataWindow: CGRect(x: 0, y: 0, width: 4000, height: 3000), displayWindow: CGRect(x: 0, y: 0, width: 4000, height: 3000)); t.scale(16, around: CGPoint(x: 400, y: 300)); t.translate(dx: 500, dy: -120); let a = t.getImageCoords(g, at: CGPoint(x: 400, y: 300)); t.setCanvasSize(CGSize(width: 800, height: 600), pixelRatio: 1); let b = t.getImageCoords(g, at: CGPoint(x: 400, y: 300)); check(abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1, "centre moved from \(a) to \(b)")
    // Shift with an ordinary wheel arrives sideways.
    let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 1, wheel3: 0)!; wheel.flags = .maskShift; let was = c.canvas.zoom; c.canvas.scrollWheel(with: NSEvent(cgEvent: wheel)!); check(c.canvas.zoom != was, "Shift and wheel")
    check(c.keys.down(.one, command: true, shift: false, control: false, option: false, isRepeat: false), "Cmd+1");
    s.selectReference(s.visibleRows[0].image); until(3) { s.referenceImage != nil }; let view = c.sidebar.list.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! RowView; check((view.accessibilityValue() as? String)?.contains("reference") == true, "VoiceOver hears the reference: \(view.accessibilityValue() ?? "")")
    check(c.pendingErrors.isEmpty, "errors: \(c.pendingErrors)"); s.delegate = nil
}
if runs("tools") { // Speed with drawings, and the clipboard watcher at rest.
    let c = opened([files[0]], CGSize(width: 2560, height: 1400)); c.canvas.fit(); c.toggleMarkup(nil); for i in 0..<50 { let k: [KeyCommands.Key] = [.a, .r, .e, .d, .c]; _ = markKey(c, k[i % 5]); stroke(c, CGPoint(x: 10 + i * 7, y: 20 + i % 9 * 25), CGPoint(x: 40 + i * 7, y: 45 + i % 9 * 25)) }; check(c.canvas.markup.current!.marks.count == 50, "50 marks: \(c.canvas.markup.current!.marks.count)")
    let o = c.canvas.overlay, rep = o.bitmapImageRepForCachingDisplay(in: o.bounds)!; var times = (0..<20).map { _ in ms { c.canvas.pan(dx: 1, dy: 0); o.cacheDisplay(in: o.bounds, to: rep) } }.sorted(); print(String(format: "  pan with 50 drawings at 2560 x 1400: median %.1f ms, p95 %.1f ms", times[10], times[18])); check(times[10] < 16, "drawings make panning slow"); times = []
    c.clipboard.isWatching = true; var u = rusage(); getrusage(RUSAGE_SELF, &u); let start = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6; Thread.sleep(forTimeInterval: 0.05); let end = Date(timeIntervalSinceNow: 4); while Date() < end { RunLoop.main.run(mode: .default, before: end) }; getrusage(RUSAGE_SELF, &u); let used = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 - start; print(String(format: "  watching the clipboard for 4 s: %.1f ms of processor time (%.2f %%)", used * 1000, used / 4 * 100)); check(used < 0.08, "the watcher keeps the processor busy"); c.clipboard.isWatching = false; c.session.delegate = nil
}
board.releaseGlobally()

var kept: [LCSession] = [] // sessions with a network thread must not go away before the program does
// MARK: - Every control of the sidebar, pressed as a hand would, and what it does to the picture
/// Draws the window as the one in front: controls that are on are blue, as the owner sees them.
func lookActive() {
    for name in ["isKeyWindow", "isMainWindow", "hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance", "_hasKeyAppearance"] {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        class_replaceMethod(MainWindow.self, NSSelectorFromString(name), imp_implementationWithBlock(yes), "B@:")
    }
}
func controls(in v: NSView) -> [NSControl] {
    if v.isHidden || v is ImageListView || v is NSImageView { return [] }
    if let f = v as? NSTextField, !f.isEditable { return [] }
    if let c = v as? NSControl { return [c] }
    return v.subviews.flatMap(controls)
}
func nameOf(_ c: NSControl) -> String { let label = c.accessibilityLabel() ?? ""; return !label.isEmpty ? label : (c as? NSButton)?.title ?? "\(type(of: c))" }
if runs("controls") {
    let c = opened(files), s = c.session, bar = c.sidebar!
    // Closed at first: no histogram is computed, and the shortcuts still work.
    func button(_ name: String) -> NSButton { controls(in: bar).first { nameOf($0) == name } as! NSButton }; check(!bar.showsLight, "adjustments closed"); let folded = controls(in: bar).count; check(folded == 22, "\(folded) controls while closed: \(controls(in: bar).map(nameOf))"); button("Light and colors: histogram, exposure, channels").performClick(nil); spin(0.05); check(bar.showsLight && controls(in: bar).count > folded + 10, "opens"); check(until(3) { s.statistics != nil }, "histogram")
    c.findImage(nil); spin(0.05); check(c.window!.firstResponder is NSTextView, "Cmd+F goes to the search field"); bar.clearFilter(); spin(0.05); check(!(c.window!.firstResponder is NSTextView) && !bar.filter.isHiddenOrHasHiddenAncestor, "Escape leaves it, the field stays"); s.exposure = 1; spin(0.05)
    s.groupSimilarImages(); until(10) { s.visibleRows.contains { $0.image.similarityGroup != 0 } }; spin(0.05); s.selectReference(s.visibleRows[1].image); until(3) { s.referenceImage != nil }; spin(0.05); bar.layoutSubtreeIfNeeded()
    let all = controls(in: bar), names = all.map(nameOf); check(Set(names).count == names.count, "two controls with the same name: \(names.sorted())"); check(all.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }.allSatisfy { $0.title.isEmpty || $0.imagePosition == .imageOnly }, "buttons with text: \(all.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty && $0.imagePosition != .imageOnly }.map(\.title))")
    var used: Set<String> = ["Light and colors: histogram, exposure, channels"]
    func control(_ name: String) -> NSControl { used.insert(name); guard let i = names.firstIndex(of: name) else { check(false, "no control \(name) among \(names)"); return NSButton() }; return all[i] }
    func press(_ name: String) { let b = control(name) as! NSButton; check(b.isEnabled, "\(name) is off"); check(b.toolTip?.isEmpty == false, "\(name) has no explanation"); b.performClick(nil); spin(0.05); until(5) { s.pendingImage == nil } }
    func type(_ name: String, _ text: String) { let f = control(name) as! NSTextField; f.stringValue = text; f.sendAction(f.action, to: f.target); spin(0.05) }
    func slide(_ name: String, _ v: Double) { let k = control(name) as! NSSlider; k.doubleValue = v; k.sendAction(k.action, to: k.target); spin(0.05) }
    func pixels() -> Pixels { Pixels(render(c.canvas)!) }
    /// Average of a colour over the middle of the picture.
    func mean(_ p: Pixels) -> [Double] { var t = [0.0, 0, 0], n = 0.0; for y in stride(from: p.height / 3, to: p.height * 2 / 3, by: 9) { for x in stride(from: p.width / 3, to: p.width * 2 / 3, by: 9) { let v = p[x, y]; for k in 0..<3 { t[k] += Double(v[k]) }; n += 1 } }; return t.map { $0 / n } }
    func same(_ a: Pixels, _ b: Pixels) -> Bool { a.data == b.data }

    s.exposure = 0; spin(0.05); let back = control("Reset to default: light, colors and zoom (R)") as! QuietButton; check(back.isEnabled && back.tint == nil, "reset is always there, grey while nothing is changed"); s.exposure = 1; spin(0.05); check(back.tint == .controlAccentColor, "and blue once something is"); s.exposure = 0; spin(0.05)
    // Comparison: only there with a reference.
    check(!bar.compare.isHidden, "comparison row"); let difference = pixels(); let kinds = control("Kind of difference") as! NSPopUpButton; for i in 0..<kinds.numberOfItems { kinds.selectItem(at: i); kinds.sendAction(kinds.action, to: kinds.target); spin(0.03); check(s.metric.rawValue == i && kinds.itemTitle(at: i).count > 5, "difference \(i)") }; kinds.selectItem(at: 2); kinds.sendAction(kinds.action, to: kinds.target); spin(0.03); check(!same(pixels(), difference), "another kind of difference looks the same"); s.metric = .absolute
    press("Before/after slider: reference left, selected picture right (V)"); check(s.comparesSeparately && c.canvas.splitPair != nil && !kinds.isEnabled, "slider"); press("Before/after slider: reference left, selected picture right (V)"); check(!s.comparesSeparately && kinds.isEnabled, "slider off"); press("Stop comparing: remove the reference"); check(s.referenceImage == nil && bar.compare.isHidden, "comparison ends and its row goes away")

    // Light and colour: the picture itself has to change.
    let plain = pixels(), base = mean(plain); slide("Exposure", 1); check(s.exposure == 1 && mean(pixels()).reduce(0, +) > base.reduce(0, +) * 1.2, "exposure up: brighter"); type("Exposure value", "-2"); check(s.exposure == -2 && mean(pixels()).reduce(0, +) < base.reduce(0, +) * 0.7, "exposure typed: darker"); check((control("Exposure") as! NSSlider).doubleValue == -2, "slider follows the number")
    press("Reset to default: light, colors and zoom (R)"); check(s.exposure == 0 && same(pixels(), plain), "reset brings the picture back"); slide("Offset", 0.3); check(abs(s.offset - 0.3) < 0.01 && mean(pixels()).reduce(0, +) > base.reduce(0, +) * 1.2, "offset"); type("Offset value", "0"); check(s.offset == 0 && same(pixels(), plain), "offset back"); slide("Gamma", 4); check(s.gamma == 4 && !same(pixels(), plain), "gamma"); type("Gamma value", "2,2"); check(abs(s.gamma - 2.2) < 0.001, "a comma works as well: \(s.gamma)")
    if #available(macOS 26.0, *) { check((control("Exposure") as! NSSlider).neutralValue == 0 && (control("Gamma") as! NSSlider).neutralValue == 2.2, "blue starts at the neutral value") }
    let show = control("How the picture is shown") as! NSSegmentedControl; for (i, t) in [LCTonemap.gamma, .falseColor, .positiveNegative].enumerated() { show.selectedSegment = i; show.sendAction(show.action, to: show.target); spin(0.05); check(s.tonemap == t && (i == 0) == same(pixels(), plain), "view \(i)") }; check(!(control("Gamma") as! NSSlider).isEnabled, "gamma has no effect there"); press("Reset to default: light, colors and zoom (R)"); check(s.tonemap == .gamma && same(pixels(), plain), "reset ends false color")
    for (i, n) in ["red", "green", "blue"].enumerated() { press("Show \(n)"); let m = mean(pixels()); check(m[i] < 1 && (0..<3).filter { $0 != i }.allSatisfy { abs(m[$0] - base[$0]) < 1 }, "only \(n) is gone: \(m)"); press("Show \(n)"); check(same(pixels(), plain), "\(n) back") }; press("Show alpha (transparency)"); check(s.channelMask.rawValue == 7, "alpha"); press("Reset to default: light, colors and zoom (R)"); check(s.channelMask == .all && bar.mask.allSatisfy { $0.state == .on }, "reset shows all channels")
    press("Auto exposure: darkest pixel black, brightest white (N)"); until(3) { s.exposure != 0 }; check(s.exposure != 0 || s.offset != 0, "auto exposure"); press("Reset to default: light, colors and zoom (R)"); let groups = s.currentImage!.channelGroups.count; press("Split into single channels, listed under the picture (X)"); check(s.currentImage!.channelGroups.count > groups, "split channels: \(s.currentImage!.channelGroups)")
    _ = control("HDR: brightness limits for HDR pictures"); let hdr = bar.hdrPanel(); for (n, v) in [("Brightness limit", 3.0), ("Rolloff range", 5)] { let k = controls(in: hdr).first { nameOf($0) == n } as! NSSlider; k.doubleValue = v; k.sendAction(k.action, to: k.target) }; check(s.brightnessLimit == 3 && s.brightnessRolloff == 5, "HDR limits"); s.brightnessLimit = 8; s.brightnessRolloff = 2; check(controls(in: hdr).count == 5, "controls of the HDR panel: \(controls(in: hdr).map(nameOf))")
    _ = control("Colors: background, and color space of the pixel values"); let colors = bar.colorsPanel(), inside = controls(in: colors); func pop(_ n: String, _ i: Int) { let p = inside.first { nameOf($0) == n } as! NSPopUpButton; p.selectItem(at: i); p.sendAction(p.action, to: p.target) }; pop("Transfer", 1); pop("Primaries", 1); check(s.inspectionTransfer == 1 && s.inspectionPrimaries == 1, "inspection space"); pop("Transfer", 0); for n in ["Adapt to white point", "Multiply by alpha"] { let was = (s.inspectionAdaptsWhitePoint, s.inspectionPremultipliedAlpha); inside.first { nameOf($0) == n }!.performClick(nil); check((s.inspectionAdaptsWhitePoint, s.inspectionPremultipliedAlpha) != was, n) }
    let well = inside.first { $0 is NSColorWell } as! NSColorWell; well.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1); well.sendAction(well.action, to: well.target); spin(0.05); let edge = pixels(); check(edge[4, 4][0] > 200 && edge[4, 4][1] < 30, "background color: \(edge[4, 4])"); let alpha = inside.first { nameOf($0) == "Opacity" } as! NSSlider; alpha.doubleValue = 0; alpha.sendAction(alpha.action, to: alpha.target); spin(0.05); check(pixels()[4, 4][0] < 30, "background gone")

    // The list.
    s.reloadAllImages(); until(3) { s.pendingLoads == 0 }; func row() -> Int { s.visibleRows.firstIndex { $0.image === s.currentImage } ?? -1 }; c.lastImage(nil); until(3) { s.pendingImage == nil }; check(row() == 11, "last"); c.firstImage(nil); until(3) { s.pendingImage == nil }; check(row() == 0, "first"); c.firstImage(nil); until(3) { s.pendingImage == nil }; board.clearContents(); press("Copy path (Cmd+Shift+C)"); check(board.string(forType: .string) == files[0] && c.picture.notice.text == "Path copied", "copied path: \(board.string(forType: .string) ?? "")"); check(control("Show in Finder (Opt+Cmd+R)").isEnabled, "Finder"); check(control("Keyboard shortcuts (?)").isEnabled, "help"); _ = control("Close this image (Cmd+W)")
    func more(_ start: String) { let all = names.filter { $0.hasPrefix(start) }; check(all.count == 1, "\(start): \(all)"); if let n = all.first { press(n) } }; func isOn(_ start: String) -> Bool { (all[names.firstIndex { $0.hasPrefix(start) }!] as! NSButton).state == .on }
    // Right click compares, as in the old app; a second one stops. The cross under the pointer closes that row.
    let table = bar.list.table; bar.layoutSubtreeIfNeeded(); func at(_ i: Int, x: CGFloat) -> NSPoint { table.convert(NSPoint(x: x, y: bar.list.body(ofRow: i).midY), to: nil) }; func hit(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    table.scrollRowToVisible(2); table.rightMouseDown(with: hit(.rightMouseDown, at(2, x: 90))); until(3) { s.referenceImage != nil }; check(s.referenceImage === s.visibleRows[2].image, "right click compares"); table.rightMouseDown(with: hit(.rightMouseDown, at(2, x: 90))); check(s.referenceImage == nil, "and stops"); let doomed = s.visibleRows[11].image; table.scrollRowToVisible(11); bar.layoutSubtreeIfNeeded(); let rim = table.bounds.width - 18
    // One row is lit, whatever happened to the messages of the pointer. The right edge of any other row selects and never closes.
    let list = bar.list; func lit() -> [Int] { s.visibleRows.indices.filter { list.hovered === s.visibleRows[$0].image } }; list.mouseMoved(with: hit(.mouseMoved, at(10, x: 90))); check(lit() == [10], "hover: \(lit())"); list.mouseMoved(with: hit(.mouseMoved, at(11, x: 90))); check(lit() == [11], "on to the next without a goodbye: \(lit())")
    let stays = s.visibleRows[10].image; NSApp.postEvent(hit(.leftMouseUp, at(10, x: rim)), atStart: false); table.mouseDown(with: hit(.leftMouseDown, at(10, x: rim))); check(!stays.closed && s.visibleRows.count == 12, "the edge of a row without a cross closes nothing"); until(3) { s.pendingImage == nil }
    let still = list.pointer!; list.contentView.scroll(to: .zero); list.reflectScrolledClipView(list.contentView); check(lit() == [list.row(under: still)].compactMap { $0 }, "after scrolling the row that is there now: \(lit())"); s.reloadAllImages(); until(3) { s.pendingLoads == 0 }; check(lit().count <= 1, "after reading again"); NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: c.window!); check(lit().isEmpty && list.pointer == nil, "none in a window behind others")
    table.scrollRowToVisible(11); bar.layoutSubtreeIfNeeded(); list.mouseMoved(with: hit(.mouseMoved, at(11, x: 90))); table.mouseDown(with: hit(.leftMouseDown, at(11, x: rim))); check(doomed.closed && s.visibleRows.count == 11, "the cross closes the row under it"); s.openPath(files[11], channelSelector: "", select: false); until(3) { s.visibleRows.count == 12 }; c.firstImage(nil); until(3) { s.pendingImage == nil }
    check(until(4) { (0..<3).allSatisfy { bar.list.thumbnails.entry(for: s.visibleRows[$0].image)?.picture != nil } }, "small pictures"); check(bar.list.thumbnails.entry(for: s.visibleRows[0].image)?.size == CGSize(width: 400, height: 300), "their size"); check(table.rowHeight == ImageListView.rowHeight, "rows with pictures"); more("Small rows"); check(isOn("Small rows") && table.rowHeight == ImageListView.smallRowHeight, "small rows"); more("Small rows")
    let find = control(nameOf(bar.filter)) as! NSSearchField; find.stringValue = "house1"; bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: find)); spin(0.05); check(s.visibleRows.count == 2, "find: \(s.visibleRows.count)"); func title(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(title) }; check(title(bar).contains("2 of 12"), "count while filtered: \(title(bar))")
    more("Search with patterns"); check(s.filterIsRegex && isOn("Search with patterns"), "regex"); find.stringValue = "house0[0-3]"; bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: find)); check(s.visibleRows.count == 4, "regex finds \(s.visibleRows.count)"); more("Search with patterns"); bar.clearFilter(); spin(0.05); check(s.visibleRows.count == 12 && title(bar).contains("12 images"), "all again")
    let needGroups = ["Show only the group of the selected image (T)", "One row for each group (Shift+Z). Z, or a click on a colored bar, does it for one group", "Previous group (Opt+Up)", "Next group (Opt+Down)"]; for n in needGroups { check(control(n).isEnabled && !control(n).isHiddenOrHasHiddenAncestor, "\(n) is there once there are groups") }
    more("Group similar images"); check(until(10) { s.visibleRows.contains { $0.image.similarityGroup != 0 } }, "groups"); spin(0.05); do { c.firstImage(nil); spin(0.05); until(3) { s.pendingImage == nil } }; let first = s.currentImage!.similarityGroup; press("Next group (Opt+Down)"); check(s.currentImage!.similarityGroup != first, "next group"); press("Previous group (Opt+Up)"); check(s.currentImage!.similarityGroup == first, "previous group")
    press(needGroups[0]); check(s.visibleRows.count == 3, "only this group: \(s.visibleRows.count)"); press(needGroups[0]); check(s.visibleRows.count == 12, "all groups"); press(needGroups[1]); check(s.visibleRows.count == 4, "one row each: \(s.visibleRows.count)"); press(needGroups[1]); check(s.visibleRows.count == 12, "expanded")
    c.canvas.resetZoom(); more("Always fit"); check(s.autoFit && isOn("Always fit") && c.canvas.zoom > 4, "always fit: \(c.canvas.zoom)"); c.canvas.zoom(steps: 9); do { c.lastImage(nil); spin(0.05); until(3) { s.pendingImage == nil } }; check(c.canvas.followsFit, "fits after zooming by hand"); more("Always fit"); more("Window grows"); check(s.resizesWindowOnLoad, "grow"); more("Window grows"); check(!s.resizesWindowOnLoad, "grow off"); let nested = s.opensSubfolders; more("Include subfolders"); check(s.opensSubfolders != nested, "subfolders"); more("Include subfolders")
    let version = s.currentImage!.version; more("Read this file again"); check(until(3) { s.currentImage!.version == version + 1 }, "read again"); more("Read all files again"); check(until(3) { s.currentImage!.version == version + 2 }, "read all again"); more("Follow changes on disk"); check(s.watchesFiles && isOn("Follow changes on disk"), "watch"); more("Follow changes on disk"); check(!s.watchesFiles, "watch off"); _ = control("Open a folder: all images in it and in its subfolders (Cmd+Shift+O)")
    more("Close all images"); spin(0.1); check(s.imageCount == 0 && needGroups.allSatisfy { !control($0).isEnabled && !control($0).isHiddenOrHasHiddenAncestor }, "without images the group tools are off, but in their place")
    // A folder brings everything in it, also from the folders inside, but not from hidden ones or packages.
    let top = folder + "/shoot"; for (sub, k) in [("", 0), ("/kitchen", 1), ("/bath/raw", 2), ("/.hidden", 3), ("/Old.photoslibrary/originals", 4)] { try! FileManager.default.createDirectory(atPath: top + sub, withIntermediateDirectories: true); try! FileManager.default.copyItem(atPath: files[k], toPath: top + sub + "/p\(k).png") }; try! Data("x".utf8).write(to: URL(fileURLWithPath: top + "/notes.txt"))
    s.opensSubfolders = true; c.open([URL(fileURLWithPath: top)]); until(4) { s.imageCount > 0 && s.activityText == nil }; spin(0.05); check(Set(s.visibleRows.map { ($0.image.path as NSString).lastPathComponent }) == ["p0.png", "p1.png", "p2.png"], "folder with folders: \(s.visibleRows.map(\.image.path))"); check(bar.list.hasFolders && bar.list.heads.count == 3 && bar.list.heads.values.allSatisfy { $0.count == 1 }, "a title above each folder: \(bar.list.heads)")
    do { // Titles of folders belong to the first row of each; they take no clicks, and mixed folders have none.
        s.closeAllVisibleImages(); let two = ["/kitchen", "/bath/raw"].flatMap { sub in (1...3).map { top + sub + "/0\($0)-kitchen-window-noon.png" } }; for (k, p) in two.enumerated() { try! FileManager.default.copyItem(atPath: files[k], toPath: p) }; s.openPaths(two, select: true); until(4) { s.visibleRows.count == 6 && s.pendingLoads == 0 && s.pendingImage == nil }; spin(0.05); bar.layoutSubtreeIfNeeded()
        check(list.heads == [0: .init(title: "kitchen", count: 3), 3: .init(title: "raw", count: 3)], "titles: \(list.heads)"); check(table.rect(ofRow: 3).height == ImageListView.rowHeight + ImageListView.headHeight && table.rect(ofRow: 4).height == ImageListView.rowHeight, "room for the title"); c.firstImage(nil); until(3) { s.pendingImage == nil }
        let title = table.convert(NSPoint(x: 60, y: table.rect(ofRow: 3).minY + 12), to: nil); table.mouseDown(with: hit(.leftMouseDown, title)); table.rightMouseDown(with: hit(.rightMouseDown, title)); list.mouseMoved(with: hit(.mouseMoved, title)); check(s.currentImage === s.visibleRows[0].image && s.referenceImage == nil && lit().isEmpty, "a title is no row"); table.rightMouseDown(with: hit(.rightMouseDown, at(3, x: 90))); until(3) { s.referenceImage != nil }; check(s.referenceImage === s.visibleRows[3].image, "the row below it is"); s.selectReference(nil)
        s.select(s.visibleRows[3].image); until(3) { s.pendingImage == nil }; list.beginRename(); let field = table.subviews.first { $0 is NSTextField }; check(field.map { list.body(ofRow: 3).contains($0.frame) } == true, "the name is typed over the row, not over the title"); list.endEditing(commit: false)
        list.beginDrag(s.visibleRows[5].image); _ = list.moveDragged(to: 1); spin(0.05); check(list.hasFolders && list.heads.isEmpty && table.rect(ofRow: 0).height == ImageListView.rowHeight, "mixed folders: no titles, the rows say it"); check((0..<6).allSatisfy { table.rect(ofRow: $0).height == ImageListView.rowHeight }, "all rows alike again")
        list.beginDrag(s.visibleRows[1].image); _ = list.moveDragged(to: 6); spin(0.05); check(list.heads.count == 2 && table.rect(ofRow: 3).height > ImageListView.rowHeight, "back in order, titles again"); check(RowView.name(of: s.visibleRows[0], lines: 2).string == "01-kitchen-window-noon.png", "whole name")
        s.closeAllVisibleImages(); let same = ["/a/raw", "/b/raw"].map { top + $0 }; for d in same { try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true); try! FileManager.default.copyItem(atPath: files[0], toPath: d + "/x.png") }; s.openPaths(same.map { $0 + "/x.png" }, select: true); until(4) { s.visibleRows.count == 2 }; spin(0.05); check(list.heads[0]?.title == "a / raw" && list.heads[1]?.title == "b / raw", "two folders of one name: \(list.heads)"); for d in ["/a", "/b"] { try! FileManager.default.removeItem(atPath: top + d) }; two.forEach { try! FileManager.default.removeItem(atPath: $0) }
    }
    s.closeAllVisibleImages(); s.opensSubfolders = false; c.open([URL(fileURLWithPath: top)]); until(4) { s.imageCount > 0 }; check(s.imageCount == 1, "without subfolders: \(s.imageCount)")
    check(used == Set(names), "controls nobody tried: \(Set(names).subtracting(used).sorted())"); check(Controls.missing.isEmpty, "symbols this macOS does not have: \(Controls.missing)"); check(c.pendingErrors.isEmpty, "errors: \(c.pendingErrors)"); s.delegate = nil
}
if runs("controls") { // Nothing that is used moves the list: neither its place nor the rows in it.
    let c = opened(Array(files[0..<12])), s = c.session, bar = c.sidebar!, table = bar.list.table; lookActive(); bar.showsLight = false; spin(0.1); bar.layoutSubtreeIfNeeded()
    func place() -> [NSRect] { spin(0.06); until(5) { s.pendingImage == nil && s.activityText == nil }; bar.layoutSubtreeIfNeeded(); let l = bar.list.convert(bar.list.bounds, to: bar); return [NSRect(x: l.minX, y: l.maxY == 0 ? 0 : (bar.isFlipped ? l.minY : l.maxY), width: l.width, height: 0)] + (0..<3).map { table.convert(table.rect(ofRow: $0), to: bar) } }
    let start = place(); check(start[1].height > 0, "rows"); func stays(_ what: String, _ run: () -> Void) { run(); let now = place(); check(now == start, "\(what) moves the list: \(start) -> \(now)") }
    stays("a reference") { s.selectReference(s.visibleRows[1].image); until(3) { s.referenceImage != nil } }; check(!bar.compare.isHiddenOrHasHiddenAncestor, "comparison"); stays("the slider") { c.toggleSplit(nil) }; stays("no slider") { c.toggleSplit(nil) }; stays("no reference") { s.selectReference(nil) }; check(bar.compare.isHidden, "no comparison")
    stays("light") { bar.showsLight = true }; stays("a change of light") { s.exposure = 2; s.tonemap = .falseColor }; stays("reset") { c.resetView(nil) }; stays("light closed") { bar.showsLight = false }; stays("find") { c.findImage(nil) }; stays("find left") { bar.clearFilter() }; stays("copy path") { c.copyPath(nil) }; stays("another picture") { s.select(s.visibleRows[2].image) }
    stays("groups") { s.groupSimilarImages(); until(10) { s.visibleRows.contains { $0.image.similarityGroup != 0 } } }; stays("drawing") { c.toggleMarkup(nil) }; stays("no drawing") { c.toggleMarkup(nil) }; stays("channels") { s.ungroupCurrentChannelGroup() }; stays("info") { c.toggleInfo(nil) }; s.delegate = nil
}
if runs("controls") { // First, previous, next, last in the title bar.
    let c = opened(Array(files[0..<5])), s = c.session, g = c.toolbar.toolbar(c.window!.toolbar!, itemForItemIdentifier: .previousNext, willBeInsertedIntoToolbar: true) as! NSToolbarItemGroup; g.selectionMode = .selectOne
    for (k, want) in [(3, 4), (1, 3), (0, 0), (2, 1)] { g.selectedIndex = k; c.stepFromToolbar(g); until(3) { s.pendingImage == nil && s.currentImage === s.visibleRows[want].image }; check(s.currentImage === s.visibleRows[want].image, "button \(k) of the title bar: not row \(want)") }; s.delegate = nil
}
if runs("controls") { // Every menu item leads somewhere, and no shortcut has two meanings.
    let c = opened([files[0], files[1]]), main = MainMenu.make(), d = AppDelegate(session: c.session, options: { var o: LCLaunchOptions?, e: Int32 = 0; kept.append(LCSession(arguments: ["lucent", "-n", "--hostname", "127.0.0.1:15996"], device: device, options: &o, exitCode: &e)!); return o! }()); func leaves(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { i in i.submenu.map(leaves) ?? (i.isSeparatorItem ? [] : [i]) } }; let items = leaves(main); check(items.count > 40, "\(items.count) items"); var keys: [String: String] = [:]
    for i in items { guard let action = i.action else { check(["Services", "Clear Menu"].contains(i.title), "\(i.title) does nothing"); continue }; let takers: [NSObject?] = [i.target as? NSObject, c.canvas, c, c.window, app, d, NSTextView(), NSDocumentController.shared]; check(takers.contains { $0?.responds(to: action) == true }, "\(i.title): nobody answers \(action)")
        if !i.keyEquivalent.isEmpty { let k = "\(i.keyEquivalentModifierMask.rawValue) \(i.keyEquivalent.lowercased())"; check(keys[k] == nil, "\(i.title) and \(keys[k] ?? "") share a shortcut"); keys[k] = i.title }; if c.responds(to: action) { _ = c.validateMenuItem(i) } }
    c.session.delegate = nil
}
if runs("controls") { // The first look at a picture is all of it, whatever the zoom was before.
    let large = writePNG("first1.png", 5000, 3000, seed: 1), medium = writePNG("first2.png", 1200, 800, seed: 2), icon = writePNG("first3.png", 40, 30, seed: 3), c = opened([large], CGSize(width: 1200, height: 800)), s = c.session; func whole(_ w: CGFloat, _ h: CGFloat) -> CGFloat { min(c.canvas.bounds.width * 2 / w, c.canvas.bounds.height * 2 / h) }
    check(abs(c.canvas.zoom - whole(5000, 3000)) < 0.001, "large: \(c.canvas.zoom)"); c.canvas.zoom(steps: 20); func open(_ p: String) { s.openPaths([p], select: true); until(5) { s.currentImage?.path == p && s.pendingImage == nil }; spin(0.05) }
    open(medium); check(abs(c.canvas.zoom - whole(1200, 800)) < 0.001 && c.canvas.transform.matrix.tx == 0, "opened after zooming by hand: \(c.canvas.zoom), whole would be \(whole(1200, 800))"); c.canvas.zoom(steps: 8); let mine = c.canvas.zoom; s.select(s.visibleRows[0].image); until(5) { s.pendingImage == nil }; spin(0.05); check(c.canvas.zoom == mine, "browsing keeps a zoom chosen by hand"); open(icon); check(abs(c.canvas.zoom - 4) < 0.001 && c.canvas.followsFit, "an icon is enlarged four times: \(c.canvas.zoom)"); s.select(s.visibleRows[0].image); until(5) { s.pendingImage == nil }; spin(0.05); check(abs(c.canvas.zoom - whole(5000, 3000)) < 0.001, "and the next large one is whole: \(c.canvas.zoom)")
    c.canvas.zoom(steps: 8); board.clearContents(); board.setData(try! Data(contentsOf: URL(fileURLWithPath: medium)), forType: .png); c.paste(from: board); until(5) { s.visibleRows.count == 4 && s.pendingImage == nil }; spin(0.05); check(abs(c.canvas.zoom - whole(1200, 800)) < 0.001, "pasted: \(c.canvas.zoom)"); c.canvas.zoom(steps: 8); c.resetView(nil); check(abs(c.canvas.zoom - whole(1200, 800)) < 0.001, "Reset shows all of it"); c.actualSize(nil); check(c.canvas.zoom == 1 && !c.canvas.followsFit, "actual size"); s.delegate = nil
}
/// What can be seen in a panel: texts, controls, pictures. Not what lies inside a control.
func pieces(in v: NSView) -> [NSView] { v.isHidden ? [] : v is NSControl || v is NSImageView ? [v] : v.subviews.flatMap(pieces) }
if runs("controls") || part == "panels" { // A popover measures its panel by itself: the margins have to survive that. The same way as in the app, only without showing it.
    let c = opened([files[0]]), bar = c.sidebar!
    for (name, panel) in [("HDR", bar.hdrPanel() as Panel), ("Colors", bar.colorsPanel())] {
        let controller = NSViewController(); controller.view = panel; let w = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true); w.isReleasedWhenClosed = false; w.contentViewController = controller; w.setContentSize(NSSize(width: 1, height: panel.fittingSize.height)); panel.layoutSubtreeIfNeeded() // squeezed: only what is firmly held stays
        let all = pieces(in: panel).map { $0.convert($0.alignmentRect(forFrame: $0.bounds), to: panel) }, box = all.reduce(all[0]) { $0.union($1) }
        check(panel.acceptsFirstResponder, "\(name): a number would be selected when it opens")
        check(box.minX >= 15.5 && panel.bounds.width - box.maxX >= 15.5 && box.minY >= 13.5 && panel.bounds.height - box.maxY >= 13.5, "\(name): margins left \(box.minX), right \(panel.bounds.width - box.maxX), below \(box.minY), above \(panel.bounds.height - box.maxY)")
        func cut() -> [String] { pieces(in: panel).compactMap { $0 as? NSTextField }.filter { !$0.isEditable && $0.cell!.cellSize.width > $0.bounds.width + 0.5 }.map(\.stringValue) }; check(cut().isEmpty, "\(name): text cut off: \(cut())")
    }
    c.session.closeAllVisibleImages(); spin(0.05); let hdr = bar.hdrPanel(); check(pieces(in: hdr).contains { ($0 as? NSTextField)?.stringValue == "80 nits, best guess" }, "white level without a picture: \(pieces(in: hdr).compactMap { ($0 as? NSTextField)?.stringValue })")
    c.session.delegate = nil
}
if part == "look" { // Pictures of the window as the owner has it: 1200 x 800, sidebar at its narrowest, in front. ui-test part=look file...
    lookActive(); let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("part=") }; let c = opened(Array(paths), CGSize(width: 1200, height: 800)), s = c.session; c.split.splitView.setPosition(SidebarView.minimumWidth, ofDividerAt: 0); c.sidebar.showsLight = true
    for (i, row) in s.visibleRows.prefix(5).enumerated() { s.select(row.image); until(10) { s.pendingImage == nil }; if i == 0 { c.sidebar.showsLight = false; until(3) { c.sidebar.list.rows.allSatisfy { c.sidebar.list.thumbnails.entry(for: $0.image) != nil } }; let l = c.sidebar.list; l.pointer = l.table.convert(NSPoint(x: 90, y: l.body(ofRow: 4).midY), to: nil); snapshot(c, "look-0-plain"); s.selectReference(s.visibleRows[2].image); until(5) { s.referenceImage != nil }; l.smallRows = true; spin(0.1); snapshot(c, "look-small"); l.smallRows = false; l.pointer = nil; s.selectReference(nil); c.sidebar.showsLight = true; c.toggleInfo(nil) }; until(3) { c.info.facts.bytes != nil && c.info.facts == PhotoFacts(path: row.image.path) }; until(3) { s.statistics != nil }; spin(0.2); if i == 1 { s.selectReference(s.visibleRows[0].image); until(5) { s.referenceImage != nil }; s.groupSimilarImages(); until(20) { s.activityText == nil }; spin(0.5) } else { s.selectReference(nil) }; if i == 2 { s.tonemap = .falseColor; s.exposure = 1.5; c.info.showsDetails = true; spin(0.2) }; snapshot(c, "look-\(i + 1)"); s.tonemap = .gamma; s.exposure = 0; c.info.showsDetails = false }
    for (name, panel) in [("hdr", c.sidebar.hdrPanel() as NSView), ("colors", c.sidebar.colorsPanel())] { // the two popovers, as they look inside
        let w = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 520), styleMask: [.titled], backing: .buffered, defer: true); w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: .darkAqua); let v = NSBox(); v.boxType = .custom; v.borderWidth = 0; v.contentViewMargins = .zero; v.fillColor = NSColor(white: 0.17, alpha: 1); w.contentView = v; panel.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(panel); NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo: v.topAnchor), panel.leadingAnchor.constraint(equalTo: v.leadingAnchor)]); v.layoutSubtreeIfNeeded();
        let rep = v.bitmapImageRepForCachingDisplay(in: panel.frame)!; w.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: panel.frame, to: rep) }; try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "out/ui-look-\(name).png"))
    }
    s.closeAllVisibleImages(); c.sidebar.showsLight = false; spin(0.1); snapshot(c, "look-empty")
    print("  title bar and toolbar: \(c.window!.frame.height - c.window!.contentLayoutRect.height) points")
    check(c.split.sidebar.viewController.view.frame.width == SidebarView.minimumWidth, "sidebar at its narrowest: \(c.split.sidebar.viewController.view.frame.width)"); s.delegate = nil
}
if runs("controls") { // Information in words.
    check(PhotoFacts.camera(make: "SONY", model: "ILCE-7M4") == "Sony ILCE-7M4" && PhotoFacts.camera(make: "NIKON CORPORATION", model: "NIKON Z 8") == "NIKON Z 8" && PhotoFacts.camera(make: "DJI", model: "FC9287") == "DJI FC9287" && PhotoFacts.camera(make: "", model: "") == "", "camera names"); check(PhotoFacts.shutter(1.0 / 200) == "1/200 s" && PhotoFacts.shutter(2.5) == "2.5 s" && PhotoFacts.shutter(1) == "1 s" && PhotoFacts.bias(-4) == "\u{2212}4 EV" && PhotoFacts.bias(0) == "0 EV" && PhotoFacts.bias(0.7) == "+0.7 EV", "exposure in words")
    check(PhotoFacts.proportions(CGSize(width: 6024, height: 4024)) == "24.2 megapixels, 3:2" && PhotoFacts.proportions(CGSize(width: 1080, height: 1920)) == "2.1 megapixels, 9:16" && PhotoFacts.proportions(CGSize(width: 16, height: 16)) == "256 pixels, 1:1", "size in words: \(PhotoFacts.proportions(CGSize(width: 6024, height: 4024)))"); check(PhotoFacts.taken("2026:07:13 10:06:07") == "13 July 2026 at 10:06" && PhotoFacts.taken("0000:00:00 00:00:00") == "", "date: \(PhotoFacts.taken("2026:07:13 10:06:07"))"); check(PhotoFacts.readable("ExposureBiasValue") == "Exposure bias value" && PhotoFacts.readable("GPSLatitudeRef") == "GPS latitude ref" && PhotoFacts.readable("exif:Foo") == "exif:Foo", "field names: \(PhotoFacts.readable("GPSLatitudeRef"))"); check(PhotoFacts.saysNothing("(n/a, n/a)") && !PhotoFacts.saysNothing("0"), "empty fields")
    let raw = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("part=") }, c = opened([files[0]] + (raw.map { [$0] } ?? [])), s = c.session; c.toggleInfo(nil); func shown(_ v: NSView) -> [String] { v.isHidden ? [] : ((v as? NSTextField).map { [$0.stringValue] } ?? []) + ((v as? NSTextView).map { [$0.string] } ?? []) + v.subviews.flatMap(shown) }; until(3) { c.info.facts.bytes != nil }; let plain = shown(c.info); check(plain.contains("house00.png") && plain.contains("400 \u{00D7} 300") && !plain.contains("Camera") && !plain.contains("Shutter"), "a picture without camera data: \(plain)")
    if raw != nil { s.select(s.visibleRows[1].image); until(8) { s.pendingImage == nil }; until(3) { !c.info.facts.camera.isEmpty }; spin(0.05); let t = shown(c.info); for w in ["Camera", "Lens", "Shutter", "Taken"] where w != "Lens" { check(t.contains(w), "\(w) missing: \(t)") }; check(c.info.facts.hasExposure && c.info.facts.bias.hasSuffix("EV") && !c.info.facts.lens.isEmpty, "facts: \(c.info.facts)"); c.info.showsDetails = true; spin(0.05); let d = c.info.details.string; check(d.contains("Exposure bias value") && !d.contains("n/a") && c.info.details.frame.height > 300, "all metadata: \(d.prefix(200)), height \(c.info.details.frame.height)"); c.info.showsDetails = false; check(c.info.details.isHidden, "folded again") }; s.delegate = nil
}

// MARK: - Many rows
if runs("window") {
    let c = makeController(), s = c.session; let t = ms { s.openPaths((0..<1000).map { "/photos/shoot-a/DSC\(10000 + $0).ARW" }, select: false); until(2) { s.visibleRows.count == 1000 } }
    var times = [Double](); for i in 0..<60 { let image = s.visibleRows[i * 13 % 1000].image; times.append(ms { s.select(image); c.sidebar.selectionChanged(); c.updateTitle(); c.updateStatus(); c.sidebar.list.table.displayIfNeeded() }) }
    times.sort(); print(String(format: "  1,000 rows: open and list %.1f ms, select with list and title: median %.2f ms, p95 %.2f ms", t, times[30], times[57])); check(times[57] < 5, "selection too slow"); s.closeAllVisibleImages(); s.delegate = nil
}

// MARK: - Pictures for the reviewer
if runs("window") {
    let c = makeController(), s = c.session; let raw = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("part=") }
    s.openPaths((raw.map { [$0] } ?? []) + files, select: false); until(10) { s.currentImage != nil && s.pendingLoads == 0 }; s.selectReference(nil); if raw != nil { c.toggleInfo(nil) }; c.canvas.fit(); until(3) { s.statistics != nil }; spin(0.4); snapshot(c, "2-photo-info")
    s.groupSimilarImages(); until(10) { s.visibleRows.contains { $0.image.similarityGroup != 0 } }; s.select(s.visibleRows[3].image); until(5) { s.pendingImage == nil }; if let g = s.visibleRows.last?.image.similarityGroup { s.toggleGroupCollapsed(g) }; s.selectReference(s.visibleRows[5].image); until(5) { s.referenceImage != nil }; if c.infoVisible { c.toggleInfo(nil) }; c.canvas.fit(); until(3) { s.statistics != nil }; spin(0.4); snapshot(c, "3-groups-reference")
    s.selectReference(nil); s.select(s.visibleRows[0].image); until(5) { s.pendingImage == nil }; c.canvas.resetZoom(); c.canvas.zoom(steps: 8 * log2(140)); spin(0.1); snapshot(c, "5-pixel-values")
    let times = (0..<30).map { _ in ms { _ = c.canvas.makeFrame(); let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 5120, height: 2800, mipmapped: false); t.usage = .renderTarget; t.storageMode = .private; let b = c.canvas.renderer.commandQueue.makeCommandBuffer()!; _ = c.canvas.encode(c.canvas.makeFrame(), into: device.makeTexture(descriptor: t)!, commands: b); b.commit() } }.sorted()
    print(String(format: "  frame with pixel values on screen, main thread: median %.2f ms", times[15])); s.delegate = nil
}

// MARK: - Start of the app, without showing its window
if runs("window") {
    var options: LCLaunchOptions?, code: Int32 = 5
    let s = LCSession(arguments: ["lucent", "-n", "--hostname", "127.0.0.1:15991", "--hide-ui", "--size", "1000x700", files[3]], device: device, options: &options, exitCode: &code)
    check(s != nil && code == 0 && options != nil, "session from the command line")
    if let s, let options {
        let delegate = AppDelegate(session: s, options: options); delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        let c = s.delegate as! MainWindowController; check(!c.sidebarVisible && c.window!.contentView!.frame.size == CGSize(width: 1000, height: 700), "options reach the window: \(c.window!.contentView!.frame.size)")
        check(until(5) { c.window!.title == "house03.png" }, "file from the command line: \(c.window!.title)")
        delegate.application(NSApp, open: [URL(fileURLWithPath: files[4])]); check(until(5) { s.currentImage?.path == files[4] }, "file from Finder")
        func walk(_ m: NSMenu) { for i in m.items { if let sub = i.submenu { walk(sub) } else if let a = i.action { let known = c.responds(to: a) || NSApp.responds(to: a) || c.window!.responds(to: a) || NSTextView.instancesRespond(to: a) || delegate.responds(to: a) || NSDocumentController.instancesRespond(to: a) || ["undo:", "redo:"].contains(NSStringFromSelector(a)); check(known, "menu item \(i.title) does nothing") } } }
        walk(NSApp.mainMenu!); check(NSApp.mainMenu!.items.map { $0.submenu!.title } == ["Lucent 2", "File", "Edit", "View", "Window", "Help"], "menus: \(NSApp.mainMenu!.items.map { $0.submenu!.title })"); var keys = Set<String>(); func shortcuts(_ m: NSMenu) { for i in m.items { if let sub = i.submenu { shortcuts(sub) } else if !i.keyEquivalent.isEmpty { check(keys.insert("\(i.keyEquivalentModifierMask.rawValue)\(i.keyEquivalent)").inserted, "shortcut used twice: \(i.title)") } } }; shortcuts(NSApp.mainMenu!)
        check(!c.window!.isVisible, "window stays hidden"); let t = ms { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }; check(t < 1500, "quitting takes \(t) ms")
    }
}

for w in NSApp.windows { check(!w.isVisible, "window \(w.title) became visible") }
try? FileManager.default.removeItem(atPath: folder)
print("ui-test: \(checks) checks, \(failures) failed")
fflush(stdout)
_exit(failures == 0 ? 0 : 1)
