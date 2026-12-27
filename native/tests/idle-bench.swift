// What the app costs while nobody touches it: processor time and wake-ups per second, with photos open. No window appears.
import Cocoa
import Metal
NSApplication.shared.setActivationPolicy(.prohibited)
MainWindowController.board = NSPasteboard(name: .init("lucent-idle-\(getpid())"))
func usage() -> (cpu: Double, wakes: Double) { var i = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return (Double(i.ri_user_time + i.ri_system_time) * Double(t.numer) / Double(t.denom) / 1e6, Double(i.ri_pkg_idle_wkups + i.ri_interrupt_wkups)) }
var options: LCLaunchOptions?, code: Int32 = 0
let session = LCSession(arguments: ["lucent", "-n", "--hostname", "127.0.0.1:15995"] + CommandLine.arguments.dropFirst(), device: MTLCreateSystemDefaultDevice()!, options: &options, exitCode: &code)!
let app = AppDelegate(session: session, options: options!); app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification)); let c = app.controller!
func rest(_ s: Double) { let end = Date(timeIntervalSinceNow: s); while Date() < end { RunLoop.main.run(mode: .default, before: end) } }
func measure(_ name: String) { rest(2); let a = usage(); rest(7); let b = usage(); print(String(format: "%@: %.2f %% of one core, %.0f wake-ups per second", name, (b.cpu - a.cpu) / 70, (b.wakes - a.wakes) / 7)); fflush(stdout) }
rest(3); measure("at rest"); session.watchesFiles = true; measure("watching files"); session.watchesFiles = false; c.clipboard.isWatching = true; measure("watching the clipboard"); _exit(0)
