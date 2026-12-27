// What automatic clipboard pictures cost: 30 screenshots of 5120 x 2880 pixels one after the other, as the window gets them. Never touches the real clipboard.
import Cocoa
import Metal
func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }
func memory() -> Double { var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }; return Double(i.phys_footprint) / 1048576 }
NSApplication.shared.setActivationPolicy(.prohibited)
let board = NSPasteboard(name: .init("lucent-capture-bench-\(getpid())")); MainWindowController.board = board
let c = MainWindowController(session: LCSession(forTestingWith: MTLCreateSystemDefaultDevice()!), options: nil)!; c.window!.setContentSize(CGSize(width: 1440, height: 900)); c.window!.contentView!.layoutSubtreeIfNeeded()
func shot(_ k: Int) -> Data { let w = 5120, h = 2880, g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!; for i in 0..<600 { g.setFillColor(CGColor(srgbRed: CGFloat((i * 37 + k * 11) % 255) / 255, green: CGFloat(i * 91 % 255) / 255, blue: CGFloat(i * 53 % 255) / 255, alpha: 1)); g.fill(CGRect(x: i * 197 % w, y: i * 113 % h, width: 420, height: 160)) }; return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])! }
let shots = (0..<3).map(shot), start = memory()
var stall = 0.0, shown: [Double] = [], most = 0.0
for k in 0..<30 {
    board.clearContents(); board.setData(shots[k % 3], forType: .png); let t = CACurrentMediaTime(); stall = max(stall, ms { c.clipboard.look() })
    while c.session.visibleRows.count < k + 1 || c.session.pendingImage != nil || c.session.currentImage !== c.session.visibleRows.last?.image { if CACurrentMediaTime() - t > 10 { print("TIMEOUT"); exit(1) }; stall = max(stall, ms { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001)) }) }
    shown.append((CACurrentMediaTime() - t) * 1000); most = max(most, memory())
}
shown.sort(); print(String(format: "30 pictures of 14.7 megapixels from the clipboard: on screen after %.0f ms (median), %.0f ms (worst); longest pause of the window %.1f ms; memory %.0f MB before, %.0f MB at most", shown[15], shown[29], stall, start, most))
Clipboard.removeFiles(); board.releaseGlobally(); fflush(stdout); _exit(0)
