import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let session: LCSession
    private let options: LCLaunchOptions
    private(set) var controller: MainWindowController?

    init(session: LCSession, options: LCLaunchOptions) {
        self.session = session
        self.options = options
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300]) // milliseconds, not 1500: most buttons are signs, their names have to come at once
        // First what was saved, then what the command line says. The window is made afterwards and shows the result.
        session.autoFit = session.autoFit || Preferences.alwaysFits
        session.opensSubfolders = session.opensSubfolders || Preferences.opensSubfolders
        session.resizesWindowOnLoad = options.resizeWindowToFit || Preferences.growsWindow
        guard let controller = MainWindowController(session: session, options: options) else {
            NSLog("Lucent: Metal setup failed")
            exit(1)
        }
        self.controller = controller
        if Preferences.isActive {
            if !options.hideUi { controller.split.splitView.autosaveName = "Lucent2Panels" } // hidden for this launch only: not remembered
            controller.window?.setFrameAutosaveName("Lucent2Window") // also restores the last size and place
            if options.hasWindowSize { controller.window?.setContentSize(options.windowSize) }
        }
        controller.apply(options)
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let controller else { return }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.wasShown = true
        Clipboard.removeLeftovers()
        if Preferences.watchesClipboard, Clipboard.refusal == nil { controller.clipboard.isWatching = true }
        if options.maximize { controller.toggleMaximized(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Two minutes behind other apps: the photos nobody sees give their memory back. The one on screen stays; its neighbours are read again in a moment.
    private var rest: DispatchWorkItem?
    func applicationDidResignActive(_ notification: Notification) {
        let work = DispatchWorkItem { [session] in session.resting = true }
        rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        rest?.cancel()
        rest = nil
        session.resting = false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        controller?.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        if controller.savesRunning == 0, !controller.mayLoseDrawings, controller.canvas.markup.unsavedCount > 0, controller.wasShown {
            controller.ask("Some drawings have not been saved.", "Save the picture (Cmd+S) or copy it (Cmd+C) to keep them.", "Quit Anyway") { controller.mayLoseDrawings = true; sender.terminate(nil) }
            return .terminateCancel
        }
        guard session.isSaving || controller.savesRunning > 0 else { return .terminateNow }
        // A file is being written: finish it first.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [session] timer in
            guard !session.isSaving, controller.savesRunning == 0 else { return }
            timer.invalidate()
            let lost = !controller.mayLoseDrawings && controller.canvas.markup.unsavedCount > 0 // drawn since, or the copy failed
            sender.reply(toApplicationShouldTerminate: !lost)
            if lost { sender.terminate(nil) } // asks this time
        }
        RunLoop.main.add(timer, forMode: .common) // macOS waits in a mode of its own
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        Clipboard.removeFiles()
        if !session.shutdown() { UserDefaults.standard.synchronize(); _exit(0) } // a slow disk or a decode nobody needs
    }

    @objc func showAbout(_ sender: Any?) {
        let credits = NSAttributedString(string: "Based on tev by Thomas Müller, GNU General Public License 3.\nAll libraries are listed in Help, About.", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }
}
