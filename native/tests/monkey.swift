// Thousands of random things a person could do, on copies of real photos, in a window that is never shown. Nothing may crash, hang, show a wrong
// state or keep memory. Usage: monkey <folder with photos to copy> [seconds] [seed]     stops at the first broken rule and prints the last steps
import Cocoa
import ImageIO
import Metal

let arguments = CommandLine.arguments, source = arguments[1], seconds = arguments.count > 2 ? Double(arguments[2])! : 45, seed = arguments.count > 3 ? UInt64(arguments[3])! : UInt64(Date().timeIntervalSince1970)
struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; var x = s; x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; return x ^ (x >> 33) } }
var dice = Dice(s: seed)
func one<T>(_ a: [T]) -> T { a[Int.random(in: 0..<a.count, using: &dice)] }
func number(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &dice) }
func chance(_ p: Double) -> Bool { number(0...1) < p }
func now() -> Double { CACurrentMediaTime() }
func memory() -> Double { var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }; return Double(i.phys_footprint) / 1048576 }
@discardableResult func until(_ s: Double, _ done: () -> Bool) -> Bool { let end = now() + s; while !done() { if now() > end { return false }; RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002)) }; return true }

let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
// Nothing may reach the owner's screen, Finder, clipboard or loudspeaker.
func replace(_ c: AnyClass, _ name: String, _ types: String, _ block: Any) { class_replaceMethod(c, NSSelectorFromString(name), imp_implementationWithBlock(block), types) }
let quiet: @convention(block) (AnyObject, Selector) -> Void = { _, _ in }; replace(MainWindow.self, "noResponderFor:", "v@::", quiet)
let nowhere: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in }; replace(MainWindowController.self, "revealInFinder:", "v@:@", nowhere); replace(NSWorkspace.self, "activateFileViewerSelectingURLs:", "v@:@", nowhere)
let board = NSPasteboard(name: .init("lucent-monkey-\(getpid())")); MainWindowController.board = board

let folder = FileManager.default.currentDirectoryPath + "/out/monkey-\(getpid())"; try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
let given = (try! FileManager.default.contentsOfDirectory(atPath: source)).filter { !$0.hasPrefix(".") }.sorted(); for f in given { try! FileManager.default.copyItem(atPath: source + "/" + f, toPath: folder + "/" + f) }
func picture(_ name: String, _ w: Int, _ h: Int, _ type: String = "public.png") { let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; for i in 0..<20 { c.setFillColor(red: number(0...1), green: number(0...1), blue: number(0...1), alpha: number(0.3...1)); c.fill(CGRect(x: i * w / 20, y: Int(number(0...1) * Double(h) / 2), width: w / 20 + 1, height: h / 2 + 1)) }; let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: folder + "/" + name) as CFURL, type as CFString, 1, nil)!; CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d) }
picture("dot.png", 1, 1); picture("wide.png", 3000, 2); picture("tall.png", 3, 2500); picture("small.png", 40, 30); picture("shot.png", 2880, 1800); picture("phone.heic", 1500, 2000, "public.heic"); try! Data("not a picture".utf8).write(to: URL(fileURLWithPath: folder + "/broken.jpg"))
let long = String(repeating: "Phòng khách rất dài ", count: 9) + ".png"; picture(long, 300, 200)
let files = (try! FileManager.default.contentsOfDirectory(atPath: folder)).sorted().map { folder + "/" + $0 }, shot = try! Data(contentsOf: URL(fileURLWithPath: folder + "/shot.png"))

let begin = memory(); var most = begin
var steps: [String] = [], total = 0, worst: [(Double, String)] = [], counts: [String: Int] = [:]
func stop(_ why: String) -> Never { print("BROKEN with seed \(seed) after \(total) steps: \(why)\n  last steps: " + steps.suffix(30).joined(separator: " | ")); fflush(stdout); try? FileManager.default.removeItem(atPath: folder); Clipboard.removeFiles(); _exit(1) }
NSSetUncaughtExceptionHandler { e in print("EXCEPTION \(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.prefix(14).joined(separator: "\n")); print("seed \(seed), last steps: " + steps.suffix(30).joined(separator: " | ")); fflush(stdout) }
let device = MTLCreateSystemDefaultDevice()!
var c: MainWindowController!
var s: LCSession { c.session }
func start() { c = MainWindowController(session: LCSession(forTestingWith: device), options: nil)!; c.window!.setContentSize(CGSize(width: 1200, height: 800)); c.window!.contentView!.layoutSubtreeIfNeeded(); c.ask = { _, _, _, go in if chance(0.5) { go() } } }
start()
let target: MTLTexture = { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1200, height: 800, mipmapped: false); d.usage = .renderTarget; d.storageMode = .shared; return device.makeTexture(descriptor: d)! }()
func draw() { let commands = c.canvas.renderer.commandQueue.makeCommandBuffer()!; if !c.canvas.encode(c.canvas.makeFrame(), into: target, commands: commands) { stop("a frame could not be drawn") }; commands.commit(); commands.waitUntilCompleted(); if let e = commands.error { stop("GPU: \(e)") } }

func key(_ k: UInt16, _ flags: NSEvent.ModifierFlags = [], up: Bool = true, again: Bool = false, text: String = "") { for t in up ? [NSEvent.EventType.keyDown, .keyUp] : [.keyDown] { c.window!.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: now(), windowNumber: c.window!.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: again, keyCode: k)!) } }
func mouse(_ t: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags, clicks: Int = 1) -> NSEvent { NSEvent.mouseEvent(with: t, location: c.canvas.convert(p, to: nil), modifierFlags: flags, timestamp: now(), windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)! }
func somewhere() -> CGPoint { CGPoint(x: number(-20...Double(c.canvas.bounds.width) + 20), y: number(-20...Double(c.canvas.bounds.height) + 20)) }
func drag(_ flags: NSEvent.ModifierFlags) { var p = somewhere(); let clicks = one([1, 1, 1, 2]); c.canvas.mouseDown(with: mouse(.leftMouseDown, p, flags, clicks: clicks)); for _ in 0..<Int(number(0...12)) { p = CGPoint(x: p.x + number(-60...60), y: p.y + number(-60...60)); c.canvas.mouseDragged(with: mouse(.leftMouseDragged, p, flags)); if chance(0.06) { one(actions).1() } }; c.canvas.mouseUp(with: mouse(.leftMouseUp, p, flags)) }
func controls(_ v: NSView) -> [NSControl] { v.isHidden || v is ImageListView || v is NSImageView || v is NSColorWell ? [] : (v as? NSControl).map { [$0] } ?? v.subviews.flatMap(controls) }
let garbage = ["0", "1", "-1", "2,5", "abc", "", "nan", "inf", "1e40", "-99999999", "0.0000001", "  3 ", "+0.5"]
func use(_ k: NSControl) {
    guard k.isEnabled else { return }
    if let b = k as? NSPopUpButton { b.selectItem(at: Int(number(0...Double(max(0, b.numberOfItems - 1))))); b.sendAction(b.action, to: b.target) } else if let b = k as? NSButton { let n = b.accessibilityLabel() ?? b.title; if !["HDR", "Colors", "All shortcuts", "Show in Finder", "Keyboard shortcuts", "Open a folder", chance(0.8) ? "Close all" : "HDR"].contains(where: n.hasPrefix) { b.performClick(nil) } }
    else if let w = k as? NSSwitch { w.performClick(nil) }
    else if let l = k as? NSSlider { l.doubleValue = number(l.minValue...l.maxValue); l.sendAction(l.action, to: l.target) } else if let g = k as? NSSegmentedControl, g.segmentCount > 0 { g.selectedSegment = Int(number(0...Double(g.segmentCount) - 0.01)); g.sendAction(g.action, to: g.target) }
    else if let f = k as? NSTextField, f.isEditable { c.window!.makeFirstResponder(f); (f.currentEditor() as? NSTextView)?.insertText(one(garbage + ["house", "[a", "dsc", ":R", "(a+)+$"]), replacementRange: NSRange(location: 0, length: f.stringValue.utf16.count)); if chance(0.7) { key(36, text: "\r") } else if chance(0.5) { c.focusPicture() } }
}
func row() -> LCImage? { let r = s.visibleRows; return r.isEmpty ? nil : one(r).image }
let plainKeys = KeyCommands.Key.allCases.map(\.rawValue) + [51, 117], modifiers: [NSEvent.ModifierFlags] = [[], [], [], [], .shift, .shift, .control, .option, [.shift, .control]]
let actions: [(String, () -> Void)] = [
    ("key", { for _ in 0..<Int(number(1...4)) { key(one(plainKeys), one(modifiers), again: chance(0.2)) } }), ("key2", { key(one(plainKeys), one(modifiers)) }), ("down", { for _ in 0..<Int(number(1...8)) { key(125, again: true) } }), ("cmd", { key(one([24, 27, 25, 29, 11, 15, 8, 18, 19, 13]), one([.command, [.command, .shift]])) }),
    ("held", { let m = one([NSEvent.ModifierFlags.shift, .control, [.shift, .control]]); c.canvas.modifiersChanged(m); draw(); if chance(0.8) { c.canvas.modifiersChanged([]) } }),
    ("sidebar", { let k = controls(c.sidebar); if !k.isEmpty { use(one(k)) } }), ("sidebar2", { let k = controls(c.sidebar); if !k.isEmpty { use(one(k)) } }), ("panel", { use(one(controls(chance(0.5) ? c.sidebar.hdrPanel() : c.sidebar.colorsPanel()))) }), ("info", { c.toggleInfo(nil); if chance(0.5) { c.info.showsDetails.toggle() } }), ("list", { c.toggleSidebar(nil) }), ("fold", { c.sidebar.showsLight.toggle() }), ("hover", { let l = c.sidebar.list; l.pointer = chance(0.1) ? nil : l.convert(NSPoint(x: number(0...Double(l.bounds.width)), y: number(0...Double(l.bounds.height))), to: nil); if chance(0.3), let p = l.pointer, let i = l.row(under: p) { let q = l.table.convert(NSPoint(x: l.table.bounds.width - 18, y: l.body(ofRow: i).midY), to: nil); func press(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: q, modifierFlags: [], timestamp: 0, windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }; NSApp.postEvent(press(.leftMouseUp), atStart: false); l.table.mouseDown(with: press(.leftMouseDown)) } }), ("folder", { if s.imageCount < 60 { c.open([URL(fileURLWithPath: folder)]) } }), ("channels", { let k = controls(c.footer); if !k.isEmpty { use(one(k)) } }),
    ("drag", { drag(one(modifiers)) }), ("drag2", { drag([]) }), ("crop", { key(8, up: false); drag([]); if chance(0.9) { c.keys.up(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!) } }), ("zoom", { c.canvas.zoom(steps: number(-12...12), around: somewhere()) }), ("move", { c.canvas.mouseMoved(with: mouse(.mouseMoved, somewhere(), [])) }), ("fit", { one([{ c.fitImage(nil) }, { c.actualSize(nil) }, { c.resetView(nil) }])() }),
    ("select", { row().map(s.select) }), ("reference", { if let r = row() { c.sidebar.list.toggleReference(r) } }), ("slider", { c.toggleSplit(nil); c.canvas.divider = number(-0.1...1.1) }), ("move row", { if let r = row() { c.sidebar.list.beginDrag(r); _ = c.sidebar.list.moveDragged(to: Int(number(0...Double(s.visibleRows.count)))) } }),
    ("open", { c.open((0..<Int(number(1...4))).map { _ in URL(fileURLWithPath: one(files)) }) }), ("open all", { if s.imageCount < 60 { c.open(files.map { URL(fileURLWithPath: $0) }) } }), ("close", { c.closeImage(nil) }), ("close all", { if chance(0.3) { c.closeAllImages(nil) } }), ("rename", { c.renameImage(nil); if chance(0.5) { (c.window!.firstResponder as? NSTextView)?.insertText("Bếp", replacementRange: NSRange(location: 0, length: 0)); key(36, text: "\r") } }),
    ("draw mode", { c.toggleMarkup(nil) }), ("tool", { if c.canvas.markup.isActive { c.canvas.markup.choose(tool: one(MarkupController.tools).tool); drag(one([[], .shift])) } }), ("tool2", { if c.canvas.markup.isActive { if let bar = c.picture.tools { use(one(controls(bar))) } } }), ("type", { if c.canvas.markup.isActive { c.canvas.markup.choose(tool: .text); let p = somewhere(); c.canvas.mouseDown(with: mouse(.leftMouseDown, p, [])); c.canvas.mouseUp(with: mouse(.leftMouseUp, p, [])); if c.canvas.markup.isTyping { (c.window!.firstResponder as? NSTextView)?.insertText("Trần ố", replacementRange: NSRange(location: 0, length: 0)); if chance(0.5) { key(36, text: "\r") } } } }), ("undo", { chance(0.6) ? c.canvas.undo(nil) : c.canvas.redo(nil) }),
    ("copy", { c.copy(Optional<Any>.none) }), ("copy colour", { c.copyColor(nil); c.copyPath(nil) }), ("paste", { if s.imageCount < 60 { board.clearContents(); board.setData(shot, forType: .png); chance(0.5) ? c.paste(from: board) : c.clipboard.look() } }), ("watch clipboard", { c.clipboard.isWatching.toggle() }), ("save", { let to = folder + "/saved." + one(["png", "exr", "jpg"]); s.saveCurrentView(toPath: to) { _ in } }), ("compose", { let t = URL(fileURLWithPath: folder + "/composed." + one(["png", "jpg", "tiff"])); c.composePicture { i, _ in if let i { DispatchQueue.global().async { _ = MainWindowController.write(i, to: t) } } } }),
    ("group", { s.groupSimilarImages() }), ("rest", { s.resting.toggle() }), ("reload", { chance(0.8) ? c.reloadImage(nil) : c.reloadAllImages(nil) }), ("watch", { s.watchesFiles.toggle() }),
    ("overwrite", { let f = one(files.filter { !$0.hasSuffix("ARW") && !$0.hasSuffix("DNG") }); let d = try? Data(contentsOf: URL(fileURLWithPath: one([f, folder + "/small.png", folder + "/shot.png"]))); try? (chance(0.3) ? d?.prefix((d?.count ?? 0) / 2) : d)?.write(to: URL(fileURLWithPath: f)) }), ("vanish", { let f = folder + "/tall.png"; if FileManager.default.fileExists(atPath: f) { try? FileManager.default.removeItem(atPath: f) } else { picture("tall.png", 3, 2500) } }),
    ("window", { c.window!.setContentSize(CGSize(width: number(780...2600), height: number(460...1500))); c.window!.contentView!.layoutSubtreeIfNeeded() }), ("bars", { c.toggleStatusBar(nil); c.toggleGrid(nil) }), ("text focus", { if let t = c.info.details as NSTextView?, !t.isHidden { c.window!.makeFirstResponder(t) } else { c.window!.makeFirstResponder(nil) } }), ("draw", { draw() }), ("overlay", { let o = c.canvas.overlay; c.canvas.updateOverlay(); if let r = o.bitmapImageRepForCachingDisplay(in: o.bounds) { o.cacheDisplay(in: o.bounds, to: r) } }), ("panels", { for v in [c.sidebar!, c.info] as [NSView] where v.bounds.width > 1 { if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r) } } }),
]
var peak = "", jumps: [(Double, String)] = [], before = memory()
func act(_ a: (String, () -> Void)) { steps.append(a.0); if steps.count > 200 { steps.removeFirst(100) }; total += 1; counts[a.0, default: 0] += 1; let t = now(); autoreleasepool { a.1(); RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: chance(0.3) ? 0.01 : 0)) }; let ms = (now() - t) * 1000; if worst.count < 400 || ms > worst.last!.0 { worst.append((ms, a.0)); worst.sort { $0.0 > $1.0 }; if worst.count > 400 { worst.removeLast() } }; let m = memory(); if m > 3000, m - before > 150 { jumps.append((m - before, a.0 + String(format: " to %.0f", m))) }; before = m; if m > most { most = m; peak = String(format: "pixels %.0f MB, textures %.0f MB, after: %@", Double(s.residentPixelBytes) / 1048576, Double(s.textureBytes) / 1048576, steps.suffix(8).joined(separator: ", ")) } }

/// The rules that have to hold whenever things have calmed down.
var refused = 0
func rules() {
    s.resting = false; c.clipboard.isWatching = false; s.watchesFiles = false; c.canvas.releaseHeldKeys()
    if !until(25, { s.pendingLoads == 0 && s.pendingImage == nil }) { stop("still busy after 25 s: \(s.pendingLoads) loads, waiting for \(s.pendingImage?.path ?? "nothing"), \(s.activityText ?? "")") }
    c.focusPicture(); until(0.25) { false }
    let rows = s.visibleRows, current = s.currentImage; refused += c.pendingErrors.count
    if let current { if current.closed || !rows.contains(where: { $0.image === current }) { stop("the picture on screen is not in the list: \(current.path)") } } else if !rows.isEmpty, rows.contains(where: { $0.image.loaded }) { stop("\(rows.count) rows, some of them read, and none selected") }
    if c.sidebar.list.rows.count != rows.count { stop("the list shows \(c.sidebar.list.rows.count) of \(rows.count)") }
    if let current, c.sidebar.list.table.selectedRow != rows.firstIndex(where: { $0.image === current }) { stop("row \(c.sidebar.list.table.selectedRow) is marked, not the picture on screen") }
    let title = current.map { ($0.name as NSString).lastPathComponent } ?? "Lucent 2"; if c.window!.title != title { stop("title \(c.window!.title) instead of \(title)") }
    let bar = c.sidebar!; if abs(bar.exposure.slider.floatValue - min(max(s.exposure, -5), 5)) > 0.01 || bar.tonemap.selectedSegment != s.tonemap.rawValue || bar.compare.isHidden != (s.referenceImage == nil) || bar.mask.enumerated().contains(where: { ($1.state == .on) != (s.channelMask.rawValue & (1 << UInt($0)) != 0) }) { stop("the sidebar does not show what is set: exposure \(bar.exposure.slider.floatValue) / \(s.exposure), \(bar.tonemap.selectedSegment) / \(s.tonemap.rawValue), comparison \(!bar.compare.isHidden) / \(s.referenceImage != nil)") }
    if !s.exposure.isFinite || !s.offset.isFinite || !s.gamma.isFinite { stop("exposure \(s.exposure), offset \(s.offset), gamma \(s.gamma)") }
    let m = c.canvas.transform.matrix; if !m.a.isFinite || m.a <= 0 || !m.tx.isFinite || !m.ty.isFinite { stop("zoom \(m)") }
    if c.infoVisible, let current { until(1) { c.info.facts.bytes != nil }; func texts(_ v: NSView) -> [String] { v.isHidden ? [] : ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }; let t = texts(c.info); if !t.contains(title) || !t.contains("\(Int(current.displayWindow.width)) \u{00D7} \(Int(current.displayWindow.height))") { stop("the info panel describes something else than \(title): \(t.prefix(6))") } }
    if current != nil { // The picture is really there: something of it is drawn when it is shown whole.
        s.tonemap = .gamma; s.exposure = 0; s.offset = 0; s.gamma = 2.2; s.channelMask = .all; s.selectReference(nil); s.hasCrop = false; until(0.05) { false }; c.canvas.fit(); if !until(5, { s.texture(for: current!, channelGroup: s.currentChannelGroup) != nil }) { stop("no texture for \(current!.path), group \(s.currentChannelGroup) of \(current!.channelGroups)") }; draw()
        if let g = c.canvas.makeFrame().image, g.size != current!.size { stop("the texture has the size \(g.size), the picture \(current!.size)") }
    }
    let budget = Double(s.pixelBudgetBytes) / 1048576, held = Double(s.residentPixelBytes) / 1048576; if held > budget * 1.5 + 600 { stop(String(format: "%.0f MB of pixels are held, the budget is %.0f MB", held, budget)) }
}
var checks = 0; let end = now() + seconds
while now() < end { for _ in 0..<Int(number(40...160)) { act(one(actions)); if now() > end + 5 { break } }; most = max(most, memory()); rules(); checks += 1 }
// Everything closed: the memory goes back.
c.canvas.markup.isActive = false; s.filter = ""; s.groupFilterEnabled = false; s.closeAllVisibleImages(); until(3) { s.pendingLoads == 0 }; until(1.5) { false }; let after = memory(), textures = s.textureBytes
let session = c.session; autoreleasepool { c.window!.contentViewController = nil; c.window!.toolbar = nil; c.window!.close(); c = nil }; until(1) { false }
print(String(format: "seed %llu: %d steps, %d rests with all rules kept, %d refusals told; memory %.0f MB at the start, %.0f at most, %.0f after closing everything; %d textures left", seed, total, checks, refused, begin, most, after, textures))
let over = worst.filter { $0.0 > 50 }; print("  steps over 50 ms: \(over.count) of \(total); longest: " + worst.prefix(8).map { String(format: "%@ %.0f ms", $0.1, $0.0) }.joined(separator: ", ")); fflush(stdout)
print("  at the most: " + peak)
print("  memory jumps above 3 GB: " + jumps.sorted { $0.0 > $1.0 }.prefix(10).map { String(format: "+%.0f %@", $0.0, $0.1) }.joined(separator: ", ")); fflush(stdout)
if ProcessInfo.processInfo.environment["PAUSE"] != nil { print("pause \(getpid())"); fflush(stdout); Thread.sleep(forTimeInterval: 25) }
try? FileManager.default.removeItem(atPath: folder); Clipboard.removeFiles(); board.releaseGlobally(); withExtendedLifetime(session) {}; _exit(after > begin + 500 ? 1 : 0)
