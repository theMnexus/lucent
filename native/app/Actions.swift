import Cocoa
import UniformTypeIdentifiers

/// What menus, buttons and keys do.
extension MainWindowController: NSMenuItemValidation, NSToolbarItemValidation {
    @objc func openImages(_ sender: Any?) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose images or a folder of images."
        panel.beginSheetModal(for: window) { [weak self] in if $0 == .OK { self?.open(panel.urls) } }
    }
    /// All images in a folder, also in the folders inside it.
    @objc func openFolder(_ sender: Any?) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        panel.message = session.opensSubfolders ? "All images in the folder and in its subfolders are opened." : "All images in the folder are opened."
        panel.beginSheetModal(for: window) { [weak self] in if $0 == .OK { self?.open(panel.urls) } }
    }
    func open(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        Preferences.noteOpened(files)
        session.openPaths(files.map(\.path), select: true)
    }
    @objc func openRecent(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { open([url]) } }
    @objc func revealInFinder(_ sender: Any?) { if let file = currentFile { NSWorkspace.shared.activateFileViewerSelecting([file]) } }

    private static let savedTypes = ["png", "jpg", "exr", "hdr", "jxl", "bmp", "qoi", "tga"]
    static let composedTypes = ["png", "jpg", "tiff", "heic"] // with drawings or the before/after slider: written by macOS
    private var isComposed: Bool { canvas.splitPair != nil || canvas.markup.current.map { !$0.marks.isEmpty } == true }

    /// The picture as shown: tone mapping, crop, both sides of the before/after slider, and the drawings.
    func composePicture(_ done: @escaping (CGImage?, String?) -> Void) {
        canvas.markup.finishText()
        guard let image = session.currentImage else { done(nil, "There is no image."); return }
        let marks = canvas.markup.current?.marks ?? [], region = session.shownRegion
        let origin = CGPoint(x: region.minX + image.dataWindow.minX - image.displayWindow.minX, y: region.minY + image.dataWindow.minY - image.displayWindow.minY)
        // Where the divider lies in the picture, counted from the left edge of what is exported.
        let split = canvas.splitPair == nil ? nil : canvas.imagePosition(x: canvas.divider * canvas.bounds.width).map { min(max(($0 - region.minX).rounded(), 0), region.width) }
        // Both sides are asked for now: exposure, crop and reference may change before they are ready.
        let both = DispatchGroup()
        var picture: CGImage?, problem: String?, before: CGImage?, place = CGPoint.zero
        both.enter()
        session.renderCurrentView { picture = $0; problem = $1; both.leave() }
        if split != nil {
            both.enter()
            session.renderReference { before = $0; place = $1; both.leave() }
        }
        both.notify(queue: .main) {
            guard let picture, !marks.isEmpty || split != nil else { done(picture, problem); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Drawing.compose(picture, marks: marks, origin: origin, before: split.map { (before, place, $0) })
                DispatchQueue.main.async { done(result, result == nil ? "Not enough memory for the picture." : nil) }
            }
        }
    }
    /// For the drawings: written by macOS, always a new file, never the original.
    static func write(_ image: CGImage, to url: URL) -> String? {
        let type = UTType(filenameExtension: url.pathExtension) ?? .png
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return "This format cannot hold drawings. Choose \(composedTypes.joined(separator: ", "))." }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return "The picture could not be encoded." }
        do { try data.write(to: url, options: .atomic); return nil } catch { return error.localizedDescription }
    }
    @objc func saveImage(_ sender: Any?) {
        guard let window, window.isVisible, window.attachedSheet == nil, let image = session.currentImage else { return }
        canvas.markup.finishText()
        let composed = isComposed, types = composed ? Self.composedTypes : Self.savedTypes, drawing = canvas.markup.current
        let panel = NSSavePanel()
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.nameFieldStringValue = ((image.path as NSString).lastPathComponent as NSString).deletingPathExtension + (composed ? " (edited).png" : ".png") // never the original's own name when something was added
        panel.message = "Saves the picture as shown. The file name decides the format: " + types.joined(separator: ", ") + "."
        panel.beginSheetModal(for: window) { [weak self] in
            guard $0 == .OK, let url = panel.url, let self else { return }
            guard session.currentImage === image else { // it was still being read when the dialog opened
                self.session(session, didFail: "Not saved: another image is shown now. Choose Save again.")
                return
            }
            guard !composed else {
                savesRunning += 1 // from here on, quitting waits for the file
                let kept = drawing?.marks ?? []
                composePicture { picture, error in
                    guard let picture else { self.savesRunning -= 1; self.session(self.session, didFail: "Failed to save image: \(error ?? "unknown error")"); return }
                    Self.encoder.async {
                        let problem = Self.write(picture, to: url)
                        DispatchQueue.main.async {
                            defer { self.savesRunning -= 1 } // last, as above
                            if let problem { self.session(self.session, didFail: "Failed to save image: \(problem)") } else { drawing?.wasKept(kept); self.picture.notice.show("Saved \(url.lastPathComponent)") }
                        }
                    }
                }
                return
            }
            session.saveCurrentView(toPath: url.path) { error in if let error { self.session(self.session, didFail: "Failed to save image: \(error)") } }
        }
    }

    @objc func reloadImage(_ sender: Any?) { session.currentImage.map(session.reload) }
    @objc func reloadAllImages(_ sender: Any?) { session.reloadAllImages() }
    @objc func closeImage(_ sender: Any?) {
        // Cmd+W belongs to the window in front: help, colors, about.
        if let front = NSApp.keyWindow, front !== window, front.styleMask.contains(.closable) { front.performClose(sender); return }
        guard let image = session.pendingImage ?? session.currentImage else { if window?.isVisible == true { window?.performClose(sender) }; return }
        close(image: image)
    }
    func close(image: LCImage) { afterAsking(about: [image], "Close Anyway") { [session] in session.close(image) } }
    @objc func closeAllImages(_ sender: Any?) { afterAsking(about: session.listedImages, "Close Anyway") { [session] in session.closeAllVisibleImages() } }

    // MARK: - Clipboard. copy: and paste: reach a text field first when one is being edited.

    @objc func copy(_ sender: Any?) {
        let count = Self.board.changeCount
        copyRequest += 1
        let request = copyRequest
        savesRunning += 1 // quitting and closing wait for it
        canvas.markup.finishText()
        let drawing = canvas.markup.current, kept = drawing?.marks ?? []
        composePicture { [weak self] image, error in
            guard let image else { if let self { savesRunning -= 1; session(session, didFail: "Failed to copy image to clipboard: \(error ?? "unknown error")") }; return }
            Self.encoder.async { // encoding a large picture takes a while; one at a time
                guard Self.board.changeCount == count else { DispatchQueue.main.async { self?.savesRunning -= 1 }; return } // something newer was copied meanwhile
                let rep = NSBitmapImageRep(cgImage: image), png = rep.representation(using: .png, properties: [:]), tiff = rep.tiffRepresentation
                DispatchQueue.main.async {
                    let board = Self.board
                    defer { self?.savesRunning -= 1 } // last: what waits for it looks at the drawings
                    guard let self, self.copyRequest == request, board.changeCount == count else { return } // only the latest copy counts
                    guard png != nil || tiff != nil else { self.session(self.session, didFail: "Failed to copy image to clipboard: it could not be encoded."); return }
                    board.clearContents()
                    let written = [(png, NSPasteboard.PasteboardType.png), (tiff, .tiff)].filter { data, type in data.map { board.setData($0, forType: type) } == true }
                    guard !written.isEmpty else { self.session(self.session, didFail: "Failed to copy image to clipboard: macOS did not take it."); return }
                    self.clipboard.skipOwnCopy()
                    drawing?.wasKept(kept)
                    self.picture.notice.show("Picture copied")
                }
            }
        }
    }
    @objc func copyPath(_ sender: Any?) {
        guard let image = session.currentImage else { return }
        Self.board.clearContents()
        Self.board.setString(image.path.hasPrefix("/") ? image.path : image.name, forType: .string)
        picture.notice.show("Path copied")
        sidebar.confirmCopiedPath()
    }
    private static let encoder = DispatchQueue(label: "lucent.clipboard", qos: .userInitiated)
    @objc func paste(_ sender: Any?) { paste(from: Self.board) }
    /// Files copied in Finder are opened; anything else has to be an image.
    func paste(from board: NSPasteboard) {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            open(urls)
            return
        }
        Clipboard(board: board).read { [weak self] file in
            guard let self else { return }
            if let file { fitsNext = true; clipboardPictures.append((session.openQuietly(file.path, select: true), file)) } else { session(session, didFail: "Failed to paste image from clipboard: no image data found in clipboard.") }
        }
    }
    /// Every picture that another app puts on the clipboard opens by itself.
    @objc func toggleClipboardWatch(_ sender: Any?) {
        if !clipboard.isWatching, let reason = Clipboard.refusal { session(session, didFail: reason); return }
        clipboard.isWatching.toggle()
        Preferences.watchesClipboard = clipboard.isWatching
        if clipboard.isWatching { clipboard.askNow { [weak self] in if Clipboard.refusal != nil { self?.clipboardRefused() } } }
        picture.notice.show(clipboard.isWatching ? "Copied pictures now open here by themselves" : "The clipboard is no longer watched")
    }

    /// The text in the picture, or in the cropped part of it.
    @objc func copyText(_ sender: Any?) {
        guard session.currentImage != nil else { return }
        guard !readsText else { return }
        readsText = true
        let count = Self.board.changeCount
        picture.notice.show("Reading text...", for: 120)
        // The first time after an installation macOS prepares its text recognition, which took 32 s here; later it takes a fraction of a second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if let self, readsText { picture.notice.show("Reading text... macOS prepares this once, it can take a minute", for: 120) } }
        session.renderCurrentView { [weak self] image, error in
            guard let image else { self?.readsText = false; self?.picture.notice.show(error ?? "There is no image."); return }
            TextRecognition.read(image) { result in
                self?.readsText = false
                guard let notice = self?.picture.notice else { return }
                switch result {
                case .failure(let error): notice.show("No text read: \(error.localizedDescription)")
                case .success(let text) where text.isEmpty: notice.show("No text found in this picture")
                case .success where Self.board.changeCount != count: notice.show("Something else was copied meanwhile: the text was not. Try again")
                case .success(let text):
                    Self.board.clearContents()
                    Self.board.setString(text, forType: .string)
                    let lines = text.split(separator: "\n").count
                    notice.show(lines == 1 ? "Copied: \(text)" : "Copied \(lines) lines of text")
                }
            }
        }
    }
    /// The colour under the pointer as #RRGGBB.
    var colorUnderPointer: String? {
        guard let (image, p) = canvas.pointed else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let n = session.readSRGBBytesX(Int(p.x), y: Int(p.y), image: image, into: &bytes, capacity: 4)
        guard n > 0 else { return nil }
        return "#" + (n < 3 ? [bytes[0], bytes[0], bytes[0]] : Array(bytes.prefix(3))).map { String(format: "%02X", $0) }.joined()
    }
    @objc func copyColor(_ sender: Any?) {
        guard let color = colorUnderPointer else { picture.notice.show("Point at the picture first"); return }
        Self.board.clearContents()
        Self.board.setString(color, forType: .string)
        picture.notice.show("Copied \(color)")
    }

    // MARK: - Drawing and comparing

    @objc func toggleMarkup(_ sender: Any?) { if session.currentImage != nil || canvas.markup.isActive { canvas.markup.isActive.toggle() } }
    @objc func removeDrawings(_ sender: Any?) { canvas.markup.removeAll() }
    @objc func toggleGrid(_ sender: Any?) { canvas.overlay.showsGrid.toggle() }
    /// Reference on the left, selected image on the right. Without a reference the image seen before this one is taken, else its neighbour.
    @objc func toggleSplit(_ sender: Any?) {
        if session.comparesSeparately, let reference = session.referenceImage, reference !== session.currentImage { // also while Shift shows one side alone
            session.comparesSeparately = false
            // A reference that was only chosen for the slider goes with it, or the picture would turn into a dark difference.
            if let chosenForSlider, session.referenceImage === chosenForSlider { session.selectReference(nil) }
            chosenForSlider = nil
            canvas.window?.invalidateCursorRects(for: canvas)
            return
        }
        chosenForSlider = nil
        guard let current = session.currentImage else { return }
        if session.pendingReference == nil, session.referenceImage == nil || session.referenceImage === current { // one that is still being read counts
            let rows = openImages, at = rows.firstIndex { $0 === current } ?? 0
            let other = session.previousImage.flatMap { p in p !== current && rows.contains { $0 === p } ? p : nil } ?? (rows.indices.contains(at - 1) ? rows[at - 1] : rows.indices.contains(at + 1) ? rows[at + 1] : nil)
            guard let other else { picture.notice.show("Open a second picture to compare with"); return }
            session.selectReference(other)
            chosenForSlider = other
        }
        canvas.divider = 0.5
        session.comparesSeparately = true
        canvas.window?.invalidateCursorRects(for: canvas)
    }

    // MARK: - View

    @objc func normalizeView(_ sender: Any?) { session.normalizeExposureAndOffset() }
    /// Everything back to how a picture looks when it is opened.
    @objc func resetView(_ sender: Any?) {
        session.resetViewParameters()
        session.tonemap = .gamma
        session.channelMask = .all
        canvas.showWhole()
    }
    @objc func actualSize(_ sender: Any?) { canvas.resetZoom() }
    @objc func fitImage(_ sender: Any?) { canvas.fit() }
    @objc func zoomIn(_ sender: Any?) { canvas.zoom(steps: 4) }
    @objc func zoomOut(_ sender: Any?) { canvas.zoom(steps: -4) }
    @objc func zoomFromToolbar(_ sender: NSToolbarItemGroup) {
        switch sender.selectedIndex {
        case 0: zoomOut(sender)
        case 1: canvas.fit()
        case 2: canvas.resetZoom()
        default: zoomIn(sender)
        }
    }
    @objc func firstImage(_ sender: Any?) { session.select(session.visibleImage(at: 0)) }
    @objc func lastImage(_ sender: Any?) { session.select(session.visibleImage(at: .max)) }
    @objc func stepFromToolbar(_ sender: NSToolbarItemGroup) {
        switch sender.selectedIndex {
        case 0: firstImage(sender)
        case 1: session.selectNext(false)
        case 2: session.selectNext(true)
        default: lastImage(sender)
        }
    }
    @objc func toggleSidebar(_ sender: Any?) { split.setCollapsed(split.sidebar, sidebarVisible) }
    @objc func toggleInfo(_ sender: Any?) { split.setCollapsed(split.info, infoVisible) }
    @objc func toggleStatusBar(_ sender: Any?) {
        picture.status.isHidden.toggle()
        Preferences.hidesStatusBar = picture.status.isHidden
        picture.needsLayout = true
        updateStatus()
    }
    @objc func toggleScrollMoves(_ sender: Any?) {
        canvas.scrollMoves.toggle()
        Preferences.scrollMoves = canvas.scrollMoves
    }
    @objc func toggleMaximized(_ sender: Any?) {
        window?.zoom(nil)
        canvas.refit()
    }
    @objc func toggleHelp(_ sender: Any?) { if window?.isVisible == true { help.toggle() } } // never on its own, also not in tests
    @objc func findImage(_ sender: Any?) { if !sidebarVisible { split.sidebar.isCollapsed = false }; sidebar.focusFilter() }
    @objc func renameImage(_ sender: Any?) { if !sidebarVisible { split.sidebar.isCollapsed = false; split.view.layoutSubtreeIfNeeded() }; sidebar.list.beginRename() } // the name is typed in the list
    @objc func groupImages(_ sender: Any?) { session.groupSimilarImages() }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .zoomPicture, .saveImage: return session.currentImage != nil
        case .previousNext: return session.visibleRows.count > 1
        case .drawOnPicture:
            item.image = NSImage(systemSymbolName: canvas.markup.isActive ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle", accessibilityDescription: canvas.markup.isActive ? "Stop drawing" : "Draw")
            return session.currentImage != nil || canvas.markup.isActive
        case .compareImages:
            item.image = NSImage(systemSymbolName: canvas.splitPair != nil ? "square.split.2x1.fill" : "square.split.2x1", accessibilityDescription: "Before and after")
            return session.currentImage != nil
        default: return true
        }
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let needImage: Set<Selector> = [#selector(saveImage), #selector(reloadImage), #selector(zoomIn), #selector(zoomOut), #selector(actualSize), #selector(copy(_:)), #selector(copyPath(_:)), #selector(normalizeView), #selector(renameImage), #selector(fitImage), #selector(copyText(_:)), #selector(copyColor), #selector(toggleSplit)]
        let needRows: Set<Selector> = [#selector(reloadAllImages), #selector(groupImages)]
        switch item.action {
        case #selector(toggleSidebar): item.title = sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
        case #selector(toggleInfo): item.title = infoVisible ? "Hide Image Info" : "Show Image Info"
        case #selector(toggleStatusBar): item.title = picture.status.isHidden ? "Show Status Bar" : "Hide Status Bar"
        case #selector(toggleScrollMoves): item.state = canvas.scrollMoves ? .on : .off
        case #selector(closeImage): item.title = session.currentImage == nil && session.pendingImage == nil ? "Close Window" : "Close Image"
        case #selector(revealInFinder): return currentFile != nil
        case #selector(firstImage), #selector(lastImage), #selector(closeAllImages): return !session.visibleRows.isEmpty // it closes what the list shows
        case #selector(toggleClipboardWatch): item.state = clipboard.isWatching ? .on : .off
        case #selector(toggleGrid): item.state = canvas.overlay.showsGrid ? .on : .off
        case #selector(toggleSplit): item.state = canvas.splitPair != nil ? .on : .off
        case #selector(toggleMarkup): item.title = canvas.markup.isActive ? "Stop Drawing" : "Draw on Picture"; return session.currentImage != nil || canvas.markup.isActive
        case #selector(removeDrawings): return canvas.markup.current.map { !$0.marks.isEmpty } == true
        default: break
        }
        guard let action = item.action else { return true }
        if needImage.contains(action) { return session.currentImage != nil }
        return !needRows.contains(action) || session.imageCount > 0
    }
}
