import Cocoa

// macOS malloc keeps freed 30 to 130 MB decode buffers unless MallocLargeCache is 0, and it reads the setting only at process start. Finder
// launches get it from LSEnvironment in Info.plist. Never re-exec those: a launch by launchd that re-execs can lose the launch handshake and
// hang without a window. Only a launch from a shell restarts itself once.
if getenv("MallocLargeCache") == nil, getppid() != 1, let path = Bundle.main.executablePath {
    setenv("MallocLargeCache", "0", 1)
    execv(path, CommandLine.unsafeArgv) // returns only on failure: carry on with the default allocator
}

guard let device = MTLCreateSystemDefaultDevice() else {
    FileHandle.standardError.write(Data("Lucent needs a GPU with Metal support.\n".utf8))
    exit(1)
}
var launchOptions: LCLaunchOptions?
var exitCode: Int32 = 0
// Help, version, conversion and files sent to a running instance end here, before any window or Dock icon exists.
guard let session = LCSession(arguments: CommandLine.arguments, device: device, options: &launchOptions, exitCode: &exitCode), let options = launchOptions else { exit(exitCode) }

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let appDelegate = AppDelegate(session: session, options: options)
application.delegate = appDelegate
application.run()
