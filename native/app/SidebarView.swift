import Cocoa

/// Everything left of the picture. Every tool has its fixed place above the list and stays there, on or off, so that nothing ever pushes the list about;
/// light and colour open below it and take their room from its end.
final class SidebarView: NSScrollView, NSSearchFieldDelegate, NSPopoverDelegate {
    static let minimumWidth: CGFloat = 250
    let session: LCSession
    let list: ImageListView
    let histogram = HistogramView(frame: .zero)
    let filter = NSSearchField()
    private unowned let actions: MainWindowController

    private(set) var exposure: SliderRow!, offset: SliderRow!, gamma: SliderRow!
    private(set) var tonemap: NSSegmentedControl!, metric: NSPopUpButton!, mask: [ChannelButton] = []
    private(set) var compare: NSView!
    private var copyPath: QuietButton!, reset: QuietButton!, adjust: QuietButton!, slider: NSButton!
    private var needImage: [NSButton] = [], tools: [(button: QuietButton, isEnabled: () -> Bool, isOn: (() -> Bool)?)] = [], hasGroups = false
    private let hint = Controls.label("Right-click an image to compare", color: .secondaryLabelColor)
    private let count = Controls.label("", size: 12, weight: .semibold)
    private var light: NSView!, folded: NSLayoutConstraint!, unfolded: NSLayoutConstraint!, hdrRow: LinkRow!, colorsRow: LinkRow!
    private let empty = NSStackView()
    private var hdr: HDRPanel?, colors: ColorsPanel?
    private var popover: NSPopover?, closed: (button: NSView, at: TimeInterval)?

    init(session: LCSession, actions: MainWindowController) {
        self.session = session
        self.actions = actions
        list = ImageListView(session: session)
        super.init(frame: .zero)
        drawsBackground = false
        automaticallyAdjustsContentInsets = false // already placed below the title bar
        hasVerticalScroller = true
        autohidesScrollers = true
        verticalScrollElasticity = .none

        histogram.heightAnchor.constraint(equalToConstant: 72 + HistogramView.gap + HistogramView.numbers).isActive = true
        let content = Flipped(), top = Controls.column([header(), searchRow(), compareRow()] + toolRows(), spacing: 2), light = lightTools()
        for v in top.arrangedSubviews.prefix(3) { top.setCustomSpacing(6, after: v) }
        self.light = light
        makeEmpty()
        content.translatesAutoresizingMaskIntoConstraints = false
        for v in [top, list, light, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        documentView = content
        registerForDraggedTypes([.fileURL])
        let fill = content.heightAnchor.constraint(equalTo: contentView.heightAnchor)
        fill.priority = .init(240) // a short window scrolls the whole sidebar instead of squeezing the list away; weaker than the window size, or it would push the window taller
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor), content.topAnchor.constraint(equalTo: contentView.topAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: contentView.heightAnchor), fill,
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 4), top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Grid.side), top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Grid.side),
            list.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), list.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4), list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            light.leadingAnchor.constraint(equalTo: top.leadingAnchor), light.trailingAnchor.constraint(equalTo: top.trailingAnchor), light.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            list.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            empty.centerXAnchor.constraint(equalTo: list.centerXAnchor), empty.centerYAnchor.constraint(equalTo: list.centerYAnchor, constant: -20), empty.widthAnchor.constraint(lessThanOrEqualTo: list.widthAnchor, constant: -24),
        ])
        folded = list.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4)
        unfolded = list.bottomAnchor.constraint(equalTo: light.topAnchor)
        list.smallRows = Preferences.smallRows
        restoreFolds()
        settingsChanged()
        viewChanged()
        rowsChanged()
        selectionChanged()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    final class Flipped: NSView { override var isFlipped: Bool { true } }

    // Files can be dropped anywhere in the window.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        actions.open(urls)
        return !urls.isEmpty
    }

    // MARK: - Sections

    /// Open or folded; remembered. Folded, the histogram is not computed at all.
    var showsLight = true { didSet { fold(); Preferences.showsLight = showsLight; if showsLight { histogram.show(session.statistics, waiting: session.currentImage != nil) } } }
    private func restoreFolds() { showsLight = Preferences.showsLight } // not in init: there no observer runs
    private func fold() {
        adjust.state = showsLight ? .on : .off
        light.isHidden = !showsLight
        (showsLight ? folded : unfolded)?.isActive = false // first: both at once cannot be
        (showsLight ? unfolded : folded)?.isActive = true
        if !showsLight, let editing = (window?.firstResponder as? NSTextView)?.delegate as? NSView, editing.isDescendant(of: light) { actions.focusPicture() } // typing ends with its field
    }

    private func lightTools() -> NSView {
        let s = session
        exposure = SliderRow("Exposure", symbol: "sun.max", neutral: 0, range: -5...5, value: 0, format: "%+.1f",
                             tooltip: "Brighter or darker, in stops: +1 doubles the light.\n\nShortcuts: E and Shift+E") { s.exposure = $0 }
        offset = SliderRow("Offset", symbol: "plusminus", neutral: 0, range: -1...1, value: 0, format: "%+.2f", tooltip: "Adds the same amount to every pixel, after the exposure. Lifts or lowers the shadows.\n\nShortcuts: O and Shift+O") { s.offset = $0 }
        gamma = SliderRow("Gamma", symbol: "circle.lefthalf.filled", neutral: 2.2, range: 0.01...5, value: 2.2, format: "%.2f",
                          tooltip: "Brightness of the midtones. 2.2 shows the picture as it is, also on an HDR display; other values change linear colors x to x^(gamma/2.2).\n\nShortcuts: G and Shift+G") { s.gamma = $0 }
        let normalize = QuietButton("wand.and.stars", "Auto exposure: darkest pixel black, brightest white (N)") { s.normalizeExposureAndOffset() }
        hdrRow = LinkRow("display", "HDR", "HDR: brightness limits for HDR pictures")
        colorsRow = LinkRow("paintpalette", "Colors", "Colors: background, and color space of the pixel values")
        hdrRow.button.onAction { [unowned self] in show(hdrPanel(), from: hdrRow.button, .maxX) }
        colorsRow.button.onAction { [unowned self] in show(colorsPanel(), from: colorsRow.button, .maxX) }
        let split = QuietButton("square.split.2x2", "Split into single channels, listed under the picture (X)") { s.ungroupCurrentChannelGroup() }
        needImage += [normalize, split]

        tonemap = NSSegmentedControl(images: [Controls.symbol("photo", label: "Normal"), Pictograms.falseColor, Controls.symbol("plus.forwardslash.minus", label: "Plus and minus")], trackingMode: .selectOne, target: nil, action: nil)
        for (i, tip) in ["Normal: the picture as it is", "False color: brightness as colors, from dark blue to red. Shows where a picture is too dark or too bright", "Plus and minus: positive values green, negative red. Useful for differences"].enumerated() { tonemap.setToolTip(tip, forSegment: i) }
        tonemap.setAccessibilityLabel("How the picture is shown")
        tonemap.segmentDistribution = .fillEqually
        tonemap.onAction { [unowned self] in s.tonemap = LCTonemap(rawValue: tonemap.selectedSegment) ?? .gamma }
        mask = ["red", "green", "blue", "alpha (transparency)"].enumerated().map { i, name in
            let b = ChannelButton(index: i)
            b.toolTip = "Show or hide the \(name) channel"
            b.setAccessibilityLabel("Show \(name)")
            b.onAction { [unowned b] in if b.state == .on { s.channelMask.insert(LCChannelMask(rawValue: 1 << UInt(i))) } else { s.channelMask.remove(LCChannelMask(rawValue: 1 << UInt(i))) } }
            return b
        }

        // Four groups with room between them: what the picture holds, its light, how it is shown, and what opens a panel of its own.
        let measured = NSView(), channels = NSView(), lamps = Controls.row(mask, equal: false)
        lamps.spacing = 11
        for v in [histogram, normalize] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; measured.addSubview(v) }
        NSLayoutConstraint.activate([histogram.topAnchor.constraint(equalTo: measured.topAnchor), histogram.bottomAnchor.constraint(equalTo: measured.bottomAnchor), histogram.leadingAnchor.constraint(equalTo: measured.leadingAnchor), histogram.trailingAnchor.constraint(equalTo: measured.trailingAnchor),
                                     normalize.trailingAnchor.constraint(equalTo: measured.trailingAnchor, constant: 5), // the sign, not its ground, stands on the edge
                                     normalize.centerYAnchor.constraint(equalTo: measured.bottomAnchor, constant: -HistogramView.numbers / 2)])
        for v in [lamps, split] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; channels.addSubview(v); v.centerYAnchor.constraint(equalTo: channels.centerYAnchor).isActive = true }
        NSLayoutConstraint.activate([channels.heightAnchor.constraint(equalToConstant: 24), lamps.leadingAnchor.constraint(equalTo: channels.leadingAnchor), split.trailingAnchor.constraint(equalTo: channels.trailingAnchor, constant: 5), split.leadingAnchor.constraint(greaterThanOrEqualTo: lamps.trailingAnchor, constant: 6)])
        let line = NSBox()
        line.boxType = .separator
        let column = Controls.column([Inset(line), Inset(measured), exposure, offset, gamma, PanelRow("eye", "View", names: 58, tonemap), PanelRow("camera.filters", "Channels", names: 58, channels), hdrRow, colorsRow], spacing: 2)
        for v in [measured.superview!, gamma, channels.superview!] as [NSView] { column.setCustomSpacing(Grid.group, after: v) }
        column.setCustomSpacing(10, after: line.superview!)
        return column
    }
    func hdrPanel() -> HDRPanel { let p = hdr ?? HDRPanel(session: session); hdr = p; p.update(); return p }
    func colorsPanel() -> ColorsPanel { let p = colors ?? ColorsPanel(session: session); colors = p; p.update(); return p }

    /// Its place is always there. Without a reference it says how to get one.
    private func compareRow() -> NSView {
        let s = session
        unowned let a = actions
        slider = QuietButton("square.split.2x1", "Before/after slider: reference left, selected picture right (V)", toggles: true) { [unowned self] in a.toggleSplit(nil); viewChanged() }
        metric = NSPopUpButton()
        metric.isBordered = false
        metric.font = .systemFont(ofSize: 12, weight: .medium)
        metric.addItems(withTitles: ["Signed", "Difference", "Squared", "Relative", "Relative squared"])
        for (i, formula) in ["E: i - r", "AE: |i - r|", "SE: (i - r)\u{00B2}", "RAE: |i - r| / (r + 0.01)", "RSE: (i - r)\u{00B2} / (r\u{00B2} + 0.01)"].enumerated() { metric.item(at: i)?.toolTip = formula }
        metric.toolTip = "What is shown of the selected picture i and the reference r while the slider is off."
        metric.setAccessibilityLabel("Kind of difference")
        metric.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metric.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metric.onAction { [unowned self] in s.metric = LCMetric(rawValue: metric.indexOfSelectedItem) ?? .error }
        let clear = QuietButton("xmark", "Stop comparing: remove the reference", size: 11) { s.selectReference(nil) }
        compare = Controls.row([slider, metric, clear], equal: false)
        let place = NSView()
        for v in [compare, hint] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; place.addSubview(v); v.centerYAnchor.constraint(equalTo: place.centerYAnchor).isActive = true }
        hint.alignment = .center
        NSLayoutConstraint.activate([place.heightAnchor.constraint(equalToConstant: 24), compare.leadingAnchor.constraint(equalTo: place.leadingAnchor), compare.trailingAnchor.constraint(equalTo: place.trailingAnchor), hint.leadingAnchor.constraint(equalTo: place.leadingAnchor), hint.trailingAnchor.constraint(equalTo: place.trailingAnchor)])
        return Card(place, inset: NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6))
    }

    /// How many images there are, and what is used most.
    private func header() -> NSView {
        unowned let a = actions // the controller owns this view
        reset = QuietButton("arrow.counterclockwise", "Reset to default: light, colors and zoom (R)") { a.resetView(nil) }
        adjust = QuietButton("slider.horizontal.3", "Light and colors: histogram, exposure, channels", toggles: true) { [unowned self] in showsLight.toggle() }
        copyPath = QuietButton("link", "Copy path (Cmd+Shift+C)") { a.copyPath(nil) }
        let folder = QuietButton("folder.badge.plus", "Open a folder: all images in it and in its subfolders (Cmd+Shift+O)") { a.openFolder(nil) }
        let help = QuietButton("questionmark.circle", "Keyboard shortcuts (?)") { a.toggleHelp(nil) }
        needImage.append(copyPath)
        let row = Controls.row([count, reset, adjust, copyPath, folder, help], equal: false)
        row.spacing = 2
        row.edgeInsets = NSEdgeInsets(top: 0, left: Grid.side, bottom: 0, right: 0)
        return row
    }
    private func searchRow() -> NSView {
        let s = session
        filter.placeholderString = "Find"
        filter.delegate = self
        filter.toolTip = "Shows only the images whose name contains this text (Cmd+F). After a colon: only channel groups with that name, as in kitchen:depth."
        filter.setContentHuggingPriority(.init(200), for: .horizontal)
        return Controls.row([filter, tool("asterisk", "Search with patterns: the search field takes regular expressions", isOn: { s.filterIsRegex }) { s.filterIsRegex.toggle() }], equal: false)
    }

    /// A button that always shows how things stand.
    private func tool(_ symbol: String, _ tooltip: String, isEnabled: @escaping () -> Bool = { true }, isOn: (() -> Bool)? = nil, _ run: @escaping () -> Void) -> QuietButton {
        let b = QuietButton(symbol, tooltip, toggles: isOn != nil) { [unowned self] in run(); updateTools() }
        tools.append((b, isEnabled, isOn))
        return b
    }
    private func updateTools() { for t in tools { t.button.isEnabled = t.isEnabled(); if let on = t.isOn { t.button.state = on() ? .on : .off } } }

    /// Three lines of five, one below the other: what is done with the files, what can be on or off, and the groups of similar images.
    private func toolRows() -> [NSView] {
        let s = session
        unowned let a = actions
        let hasImage = { s.currentImage != nil }, grouped = { [unowned self] in hasGroups }
        func line(_ symbol: String, _ name: String, _ five: [QuietButton]) -> NSView {
            let row = Controls.row(five, equal: false), place = NSView()
            row.spacing = 4.5
            row.translatesAutoresizingMaskIntoConstraints = false
            place.addSubview(row) // the signs, not their grounds, stand on the edges
            NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: place.topAnchor), row.bottomAnchor.constraint(equalTo: place.bottomAnchor), row.leadingAnchor.constraint(equalTo: place.leadingAnchor, constant: -5), row.trailingAnchor.constraint(lessThanOrEqualTo: place.trailingAnchor, constant: 5)])
            place.setContentHuggingPriority(.init(200), for: .horizontal)
            return PanelRow(symbol, name, names: 58, place)
        }
        return [
            line("photo.on.rectangle", "Files", [
                tool("xmark", "Close this image (Cmd+W)", isEnabled: hasImage) { a.closeImage(nil) },
                tool("folder", "Show in Finder (Opt+Cmd+R)", isEnabled: hasImage) { a.revealInFinder(nil) },
                tool("arrow.clockwise", "Read this file again from the disk (Cmd+R)", isEnabled: hasImage) { a.reloadImage(nil) },
                tool("arrow.triangle.2.circlepath", "Read all files again (Cmd+Shift+R)", isEnabled: { s.imageCount > 0 }) { a.reloadAllImages(nil) },
                tool("rectangle.stack.badge.minus", "Close all images (Cmd+Shift+W). The files stay", isEnabled: { [unowned self] in !list.rows.isEmpty }) { a.closeAllImages(nil) },
            ]),
            line("switch.2", "Options", [
                tool("arrow.up.left.and.down.right.magnifyingglass", "Always fit: every picture is shown as a whole", isOn: { s.autoFit }) { s.autoFit.toggle(); Preferences.alwaysFits = s.autoFit; if s.autoFit { a.fitImage(nil) } },
                tool("macwindow.badge.plus", "Window grows to the size of each new picture", isOn: { s.resizesWindowOnLoad }) { s.resizesWindowOnLoad.toggle(); Preferences.growsWindow = s.resizesWindowOnLoad; if s.resizesWindowOnLoad { a.resizeWindowToImage() } },
                tool("bolt.badge.automatic", "Follow changes on disk: a picture that is saved again shows up at once", isOn: { s.watchesFiles }) { s.watchesFiles.toggle() },
                tool("folder.badge.gearshape", "Include subfolders when a folder is opened", isOn: { s.opensSubfolders }) { s.opensSubfolders.toggle(); Preferences.opensSubfolders = s.opensSubfolders },
                tool("list.bullet", "Small rows: more images in the list, without small pictures", isOn: { [unowned self] in list.smallRows }) { [unowned self] in list.smallRows.toggle(); Preferences.smallRows = list.smallRows },
            ]),
            line("square.stack.3d.up", "Groups", [
                tool("wand.and.rays", "Group similar images (M)", isEnabled: { s.imageCount > 1 }) { s.groupSimilarImages() },
                tool("line.3.horizontal.decrease", "Show only the group of the selected image (T)", isEnabled: grouped, isOn: { s.groupFilterEnabled }) { s.groupFilterEnabled.toggle() },
                tool("rectangle.compress.vertical", "One row for each group (Shift+Z). Z, or a click on a colored bar, does it for one group", isEnabled: grouped, isOn: { s.allGroupsCollapsed }) { s.allGroupsCollapsed.toggle() },
                tool("chevron.up.2", "Previous group (Opt+Up)", isEnabled: grouped) { s.selectNeighborGroup(false) },
                tool("chevron.down.2", "Next group (Opt+Down)", isEnabled: grouped) { s.selectNeighborGroup(true) },
            ]),
        ]
    }

    /// In place of an empty list: what to do first. A click opens a folder.
    private func makeEmpty() {
        let picture = NSImageView(image: Controls.symbol("photo.stack", "photo.on.rectangle", label: "", size: 30, weight: .light)), text = NSTextField(wrappingLabelWithString: "Drop photos or a folder here,\nor click to open a folder")
        picture.contentTintColor = .tertiaryLabelColor
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.alignment = .center
        text.isSelectable = false
        empty.orientation = .vertical
        empty.spacing = 10
        empty.setViews([picture, text], in: .center)
        empty.addGestureRecognizer(Click { [unowned self] in actions.openFolder(nil) })
    }

    private func show(_ panel: Panel, from button: NSView, _ edge: NSRectEdge) {
        if let closed, closed.button === button, ProcessInfo.processInfo.systemUptime - closed.at < 0.4 { return } // this same click has just closed it
        popover?.close()
        let p = NSPopover(), controller = NSViewController()
        controller.view = panel
        p.contentViewController = controller
        p.behavior = .transient
        p.delegate = self
        panel.popover = p
        opener = button
        p.show(relativeTo: button.bounds, of: button, preferredEdge: edge)
        panel.window?.makeKey()
        panel.window?.makeFirstResponder(panel)
        popover = p
    }
    private weak var opener: NSView?
    func popoverWillClose(_ note: Notification) { if let opener, note.object as? NSPopover === popover { closed = (opener, ProcessInfo.processInfo.systemUptime) } }

    // MARK: - Updates from the session

    func viewChanged() {
        exposure.show(session.exposure)
        offset.show(session.offset)
        gamma.show(session.gamma)
        gamma.isEnabled = session.tonemap == .gamma
        tonemap.selectedSegment = session.tonemap.rawValue
        tonemap.selectedSegmentBezelColor = session.tonemap == .gamma ? .tertiaryLabelColor : .controlAccentColor // blue only for what differs from the plain picture
        metric.selectItem(at: session.metric.rawValue)
        metric.isEnabled = !session.comparesSeparately
        slider.state = session.comparesSeparately ? .on : .off
        for (i, b) in mask.enumerated() { b.state = session.channelMask.rawValue & (1 << UInt(i)) != 0 ? .on : .off }
        let changed = session.exposure != 0 || session.offset != 0 || abs(session.gamma - 2.2) > 0.001 || session.tonemap != .gamma || session.channelMask != .all
        reset.tint = changed ? .controlAccentColor : nil // always there; blue while something differs from the plain picture
        hdrRow.text = session.clipToLdr ? "Off" : session.brightnessLimit == 8 ? "No limit" : String(format: "%+.1f stops", session.brightnessLimit)
        colorsRow.text = LCSession.transferNames[session.inspectionTransfer] + ", " + LCSession.primariesNames[session.inspectionPrimaries]
        hdr?.update()
        colors?.update()
        updateTools()
    }
    func settingsChanged() { updateTools() }
    func rowsChanged() {
        list.rowsChanged()
        hasGroups = list.rows.contains { $0.image.similarityGroup != 0 } || session.groupFilterEnabled
        updateTools()
        empty.isHidden = session.imageCount > 0 || session.activityText != nil
        updateCount()
        if filter.currentEditor() == nil, filter.stringValue != session.filter { filter.stringValue = session.filter }
    }
    func selectionChanged() {
        list.selectionChanged()
        needImage.forEach { $0.isEnabled = session.currentImage != nil }
        compare.isHidden = session.referenceImage == nil
        hint.isHidden = !compare.isHidden
        updateTools()
        hdr?.update()
    }
    /// The button says for a moment that it worked.
    func confirmCopiedPath() {
        copyPath.image = Controls.symbol("checkmark", label: "", weight: .bold)
        copyPath.tint = .systemGreen
        confirmations += 1
        let mine = confirmations
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, confirmations == mine else { return }
            copyPath.image = Controls.symbol("link", label: "")
            copyPath.tint = nil
        }
    }
    private var confirmations = 0
    func progressChanged() { updateCount(); empty.isHidden = session.imageCount > 0 || session.activityText != nil }
    /// "12 of 60" while a search hides some; what is going on while something is.
    private func updateCount() {
        let all = Int(session.imageCount), shown = list.rows.count
        count.stringValue = session.activityText ?? (all == 0 ? "" : shown == all ? "\(all) image\(all == 1 ? "" : "s")" : "\(shown) of \(all)")
        count.toolTip = count.stringValue
    }

    // MARK: - Filter

    func controlTextDidChange(_ obj: Notification) { if obj.object as? NSSearchField === filter { session.filter = filter.stringValue } }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) { clearFilter(); return true }
        if selector == #selector(insertNewline(_:)) { actions.focusPicture(); return true }
        return false
    }
    func clearFilter() { filter.stringValue = ""; session.filter = ""; actions.focusPicture() }
    func focusFilter() {
        window?.makeFirstResponder(filter)
        filter.currentEditor()?.selectAll(nil)
    }
}
