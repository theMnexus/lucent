import Cocoa

/// Window that hands every key to the key table first, before macOS input methods can see plain letters.
final class MainWindow: NSWindow {
    weak var controller: MainWindowController?
    /// A text field is being edited: letters belong to it.
    var isEditingText: Bool { (firstResponder as? NSTextView)?.isEditable == true }

    /// With keyboard navigation turned on in System Settings, a button or slider can have the focus: these keys are for it.
    private func isForFocusedControl(_ event: NSEvent) -> Bool {
        guard firstResponder is NSControl, !(firstResponder is NSTableView), let key = KeyCommands.Key(rawValue: event.keyCode) else { return false }
        return [.space, .enter, .padEnter, .left, .right, .up, .down].contains(key)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where !isEditingText && !isForFocusedControl(event):
            let f = event.modifierFlags
            if controller?.canvas.markup.keyDown(event.keyCode, command: f.contains(.command), shift: f.contains(.shift), option: f.contains(.option), control: f.contains(.control)) == true { return }
            if controller?.keys.down(event) == true { return }
        case .keyUp: controller?.keys.up(event)
        case .flagsChanged: controller?.canvas.modifiersChanged(event.modifierFlags)
        default: break
        }
        super.sendEvent(event)
    }

    /// A command key that is held down runs its command once. Closing, zooming and undoing may repeat.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isARepeat, event.modifierFlags.contains(.command), !isEditingText, let key = KeyCommands.Key(rawValue: event.keyCode), ![.w, .equal, .minus, .padPlus, .padMinus, .z].contains(key) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, LCSessionDelegate {
    let session: LCSession
    let canvas: CanvasView
    private(set) var sidebar: SidebarView!
    let info = InfoPanel()
    let footer: ChannelGroupBar
    let picture: PictureView
    private(set) var split: MainSplit!
    private(set) lazy var toolbar = MainToolbar(controller: self)
    private(set) lazy var keys = KeyCommands(controller: self)
    private(set) lazy var help = HelpWindow(session: session)
    private var observers: [NSKeyValueObservation] = []
    /// Set when files were opened: the first of them to appear may grow the window. Browsing with the arrow keys never does.
    private var growForOpenedImage = false
    /// The next picture that appears was opened, pasted or copied, not reached by browsing: it is shown whole, whatever the zoom was.
    var fitsNext = false
    private weak var shownImage: LCImage?
    private var shownSize = CGSize.zero
    private var wasEmpty = true
    static var board = NSPasteboard.general // the tests use one of their own
    let clipboard = Clipboard(board: MainWindowController.board)
    /// Set once the user agreed to lose drawings by closing the window.
    var mayLoseDrawings = false
    var chosenForSlider: LCImage?
    private var errors: [String] = []
    var copyRequest = 0, readsText = false
    /// Copies and files that are not finished. Closing and quitting wait for them: until then drawings count as unsaved, and a copy would be lost.
    var savesRunning = 0 { didSet { if savesRunning == 0 { let go = afterSaves; afterSaves = []; go.forEach { $0() } } } }
    private var afterSaves: [() -> Void] = []

    init?(session: LCSession, options: LCLaunchOptions?) {
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = try? Renderer(device: device) else { return nil }
        self.session = session
        canvas = CanvasView(session: session, renderer: renderer, lowDynamicRange: options?.lowDynamicRange ?? false)
        footer = ChannelGroupBar(session: session)
        picture = PictureView(canvas: canvas, channels: footer)
        let size = options?.windowSize ?? CGSize(width: 1200, height: 800)
        let window = MainWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        sidebar = SidebarView(session: session, actions: self)
        split = MainSplit(sidebar: sidebar, picture: picture, info: info)
        window.controller = self
        window.delegate = self
        // An ordinary opaque window. The sidebar brings its own system material; nothing of the desktop shines through title bar or picture.
        window.appearance = NSAppearance(named: .darkAqua) // a dark frame does not tint the eye while judging photos
        window.toolbarStyle = .unifiedCompact // the lower of the two standard heights: more room for the picture
        window.contentViewController = split
        window.toolbar = toolbar.toolbar
        window.minSize = NSSize(width: 780, height: 460) // room for sidebar, picture and info panel together
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.isRestorable = false // the app makes its one window itself
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        window.initialFirstResponder = canvas
        window.makeFirstResponder(canvas)
        observers = [split.sidebar.observe(\.isCollapsed) { [weak self] _, _ in DispatchQueue.main.async { self?.panelsChanged() } },
                     split.info.observe(\.isCollapsed) { [weak self] _, _ in DispatchQueue.main.async { self?.panelsChanged() } }]
        canvas.onFilesDropped = { [unowned self] in open($0) }
        canvas.onPointerOrZoomChanged = { [unowned self] in updateStatus() }
        picture.status.isHidden = Preferences.hidesStatusBar
        canvas.scrollMoves = Preferences.scrollMoves
        info.onReveal = { [unowned self] in revealInFinder(nil) }
        info.onCopyPath = { [unowned self] in copyPath(nil) }
        canvas.markup.onChange = { [unowned self] in markupChanged() }
        clipboard.onPicture = { [unowned self] in showClipboardPicture($0) }
        clipboard.onRefused = { [unowned self] in clipboardRefused() }
        if let options { apply(options) }
        session.delegate = self
        self.session(session, didChange: [.rows, .selection, .view, .settings, .progress])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Session

    func session(_ session: LCSession, didChange changes: LCChange) {
        if changes.contains(.opened) { growForOpenedImage = true; fitsNext = true }
        if changes.contains(.rows) { sidebar.rowsChanged(); removeClosedPictures() }
        if let chosen = chosenForSlider, chosen.closed { // the picture the slider had picked is gone: no comparison with yet another one
            chosenForSlider = nil
            session.comparesSeparately = false
            session.selectReference(nil)
        }
        if changes.contains(.selection) { selectionChanged(); if session.currentImage !== markedImage { markedImage = session.currentImage; canvas.markup.imageChanged() } } else if changes.contains(.rows) { footer.update() }
        if changes.contains(.view) { sidebar.viewChanged() }
        if changes.contains(.settings) {
            sidebar.settingsChanged()
        }
        if changes.contains(.progress) { sidebar.progressChanged() }
        if sidebar.showsLight, !changes.isDisjoint(with: [.statistics, .selection, .view]) { sidebar.histogram.show(session.statistics, waiting: session.currentImage != nil) }
        if !changes.isDisjoint(with: [.texture, .view, .selection, .graphics]) { canvas.setNeedsDraw() }
        if !changes.isDisjoint(with: [.selection, .rows]) { updateTitle() }
        if !changes.isDisjoint(with: [.selection, .view, .texture]) { updateStatus() }
        if changes.contains(.focus), let window, wasShown { // 9: also out of the Dock
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    /// Set by the app once the window is on screen for the first time. Until then nothing here may bring it up.
    var wasShown = false

    /// Command line choices about the window. Applied again after the saved layout was restored, so they win.
    func apply(_ options: LCLaunchOptions) {
        guard options.hideUi else { return }
        split.sidebar.isCollapsed = true
        split.info.isCollapsed = true
        picture.status.isHidden = true
    }

    var infoVisible: Bool { !split.info.isCollapsed }
    var sidebarVisible: Bool { !split.sidebar.isCollapsed }

    /// Sidebar or info panel was opened or closed, by button, menu, key or by dragging its edge.
    func panelsChanged() {
        if infoVisible { info.show(session.currentImage) }
        updateChannelBar()
        if !sidebarVisible, window?.firstResponder !== canvas { focusPicture() }
    }
    private func updateChannelBar() {
        let hidden = (session.currentImage?.channelGroups.count ?? 0) < 2 || !sidebarVisible // one group is no choice
        if footer.isHidden != hidden { footer.isHidden = hidden; picture.needsLayout = true }
        footer.update()
    }

    private weak var markedImage: LCImage?

    // MARK: - Drawing

    func markupChanged() {
        let on = canvas.markup.isActive
        if on, picture.tools == nil {
            picture.tools = MarkupBar(markup: canvas.markup, copy: { [unowned self] in copy(nil) }, save: { [unowned self] in saveImage(nil) })
            focusPicture() // the letters choose tools now, wherever the keys went before
        }
        if let tools = picture.tools, tools.isHidden == on { tools.isHidden = !on; picture.needsLayout = true; focusPicture() }
        picture.tools?.update()
        window?.invalidateCursorRects(for: canvas)
        window?.toolbar?.validateVisibleItems()
    }

    /// Asks before drawings are lost that were neither saved nor copied.
    func afterAsking(about images: [LCImage], _ action: String, _ go: @escaping () -> Void) {
        if savesRunning > 0 { afterSaves.append { [weak self] in self?.afterAsking(about: images, action, go) }; return }
        let n = canvas.markup.unsaved(among: images)
        guard n > 0 else { go(); return }
        ask("Your drawings on \(n == 1 ? "this picture" : "\(n) pictures") have not been saved.", "Save the picture (Cmd+S) or copy it (Cmd+C) to keep them.", action, go)
    }
    /// Replaced by the tests, which have no window on screen.
    lazy var ask: (String, String, String, @escaping () -> Void) -> Void = { [unowned self] title, text, action, go in
        guard let window, wasShown, window.attachedSheet == nil else { return }
        NSApp.unhide(nil) // the question must be seen, also from the Dock or a hidden app
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { go() } }
    }
    var openImages: [LCImage] { session.visibleRows.map(\.image) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if savesRunning > 0 { afterSaves.append { [weak self] in self?.window?.performClose(nil) }; return false }
        if mayLoseDrawings || canvas.markup.unsavedCount == 0 { return true }
        ask("Some drawings have not been saved.", "Save the picture (Cmd+S) or copy it (Cmd+C) to keep them.", "Quit Anyway") { [weak self] in self?.mayLoseDrawings = true; self?.window?.close() }
        return false
    }

    // MARK: - Clipboard pictures

    private func showClipboardPicture(_ url: URL) {
        // While something is compared or drawn, the new picture waits in the list.
        fitsNext = !canvas.markup.isActive && session.referenceImage == nil
        clipboardPictures.append((session.openQuietly(url.path, select: !canvas.markup.isActive && session.referenceImage == nil), url))
        picture.notice.show("New picture from the clipboard")
    }
    /// Their files take room on the disk only as long as the picture is open.
    var clipboardPictures: [(image: LCImage, file: URL)] = []
    private func removeClosedPictures() {
        for p in clipboardPictures where p.image.closed { try? FileManager.default.removeItem(at: p.file) }
        clipboardPictures.removeAll { $0.image.closed }
    }
    func clipboardRefused() {
        clipboard.isWatching = false
        Preferences.watchesClipboard = false
        if let reason = Clipboard.refusal { session(session, didFail: reason) }
    }

    private func selectionChanged() {
        let image = session.currentImage
        sidebar.selectionChanged()
        if infoVisible { info.show(image) }
        updateChannelBar()
        if image == nil, session.pendingImage == nil { wasEmpty = true } // between two images there is a moment without one: that is not a new start
        guard let image else { shownImage = nil; return }
        let size = image.displayWindow.size, resized = size != shownSize
        shownSize = size
        guard image !== shownImage else {
            if session.pendingImage == nil { fitsNext = false; growForOpenedImage = false } // the opened picture was given up for the one that is there
            if resized { canvas.refit() } // read again, with another size
            return
        }
        let first = wasEmpty || fitsNext && session.pendingImage == nil
        if session.pendingImage == nil { fitsNext = false }
        wasEmpty = false
        shownImage = image
        if growForOpenedImage, session.pendingImage == nil {
            growForOpenedImage = false
            if session.resizesWindowOnLoad { resizeWindowToImage() }
        }
        // A picture that filled the window keeps filling it from image to image; once zoomed by hand, zoom and place stay for comparing.
        if session.autoFit { canvas.fit() } else if first || canvas.followsFit { canvas.showWhole() }
    }

    func session(_ session: LCSession, didFail message: String) {
        growForOpenedImage = false
        fitsNext = false
        errors.append(message)
        showNextError()
    }
    private func showNextError() {
        guard let window, window.isVisible, window.attachedSheet == nil, !errors.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Lucent could not do that"
        alert.informativeText = errors.removeFirst()
        alert.beginSheetModal(for: window) { [weak self] _ in DispatchQueue.main.async { self?.showNextError() } }
    }
    var pendingErrors: [String] { errors }

    // MARK: - Title and status bar

    /// The file on screen, if it exists on disk (a pasted or network image does not).
    var currentFile: URL? { shownFile?.image === session.currentImage ? shownFile?.url : nil }
    private static let disk = DispatchQueue(label: "lucent.file", qos: .userInitiated)
    /// Asked aside: a sleeping drive takes seconds to answer.
    private func findFile(of image: LCImage) {
        shownFile = (image, nil)
        let path = image.path
        guard path.hasPrefix("/") else { return }
        Self.disk.async { [weak self] in
            let there = FileManager.default.fileExists(atPath: path)
            DispatchQueue.main.async {
                guard let self, there, self.shownFile?.image === image else { return }
                self.shownFile = (image, URL(fileURLWithPath: path))
                self.updateTitle()
                self.window?.toolbar?.validateVisibleItems() // Share asks for the file only then
            }
        }
    }

    func updateTitle() {
        guard let window else { return }
        let image = session.pendingImage ?? session.currentImage
        let title = image.map { ($0.name as NSString).lastPathComponent } ?? "Lucent 2"
        if window.title != title { window.title = title }
        let row = image.map { session.rowIndex(of: $0) } ?? NSNotFound, count = session.visibleRows.count
        let place = image == nil ? "" : session.pendingImage != nil ? "Reading..." : row == NSNotFound ? "" : "\(row + 1) of \(count)"
        if window.subtitle != place { window.subtitle = place }
        // The icon beside the title: drag it, or Cmd+click for the folders. None while the title names a file that is still being read.
        if session.pendingImage != nil { shownFile = nil } else if shownFile?.image !== session.currentImage { shownFile = nil; session.currentImage.map(findFile) }
        if window.representedURL != shownFile?.url { window.representedURL = shownFile?.url }
    }
    private var shownFile: (image: LCImage, url: URL?)?

    /// Channel group, zoom and size; the pixel under the pointer with its values as numbers and as sRGB bytes.
    func updateStatus() {
        guard !picture.status.isHidden else { return }
        guard let image = session.currentImage else { picture.status.pixel.stringValue = ""; picture.status.facts.stringValue = ""; return }
        let zoom = Int((canvas.zoom * 100).rounded())
        picture.status.facts.stringValue = [session.currentChannelGroup, "\(zoom)%", "\(Int(image.displayWindow.width)) x \(Int(image.displayWindow.height))"].filter { !$0.isEmpty }.joined(separator: "     ")
        guard let (image, p) = canvas.pointed else { picture.status.pixel.stringValue = ""; return }
        let x = Int(p.x), y = Int(p.y)
        var values = [Float](repeating: 0, count: 4), bytes = [UInt8](repeating: 0, count: 4)
        let n = session.readPixelX(x, y: y, image: image, applyInspection: true, into: &values, capacity: 4), m = session.readSRGBBytesX(x, y: y, image: image, into: &bytes, capacity: 4)
        // Counted from the corner of the picture that is shown and exported; some raw files keep a border around it.
        let left = image.displayWindow.minX - image.dataWindow.minX, top = image.displayWindow.minY - image.dataWindow.minY
        picture.status.pixel.stringValue = String(format: "%d, %d  (%.3f, %.3f)     ", x - Int(left), y - Int(top), (p.x - left) / image.displayWindow.width, (p.y - top) / image.displayWindow.height)
            + values.prefix(n).map { String(format: "%.3f", $0) }.joined(separator: "  ") + "     #" + bytes.prefix(m).map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - Window

    func windowDidResignKey(_ notification: Notification) { canvas.releaseHeldKeys() }
    func windowDidBecomeKey(_ notification: Notification) { canvas.modifiersChanged(NSEvent.modifierFlags) }
    func windowDidEndSheet(_ notification: Notification) { showNextError() }
    func windowDidChangeOcclusionState(_ notification: Notification) { showNextError() }
    func focusPicture() { window?.makeFirstResponder(canvas) }

    /// Grows the window until the image fits at the current zoom of one image pixel per screen pixel. Never shrinks it, never leaves the screen.
    func resizeWindowToImage() {
        guard let window, let image = session.currentImage, !window.isZoomed, !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main else { return }
        window.setFrame(Self.grownFrame(window.frame, canvas: canvas.frame.size, image: image.displayWindow.size, scale: window.backingScaleFactor, screen: screen.visibleFrame), display: true)
    }
    static func grownFrame(_ frame: NSRect, canvas: CGSize, image: CGSize, scale: CGFloat, screen: NSRect) -> NSRect {
        let width = min(max(frame.width, frame.width - canvas.width + image.width / scale), max(screen.width, frame.width))
        let height = min(max(frame.height, frame.height - canvas.height + image.height / scale), max(screen.height, frame.height))
        var x = frame.midX - width / 2, y = frame.midY - height / 2
        x = min(max(x, screen.minX), max(screen.minX, screen.maxX - width))
        y = min(max(y, screen.minY), max(screen.minY, screen.maxY - height))
        return NSRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }
}
