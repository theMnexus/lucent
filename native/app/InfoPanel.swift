import Cocoa

/// What is worth knowing about the current image: size first, then how the photo was taken, colour and file. Everything else the file says is
/// folded away below. The views are made once and only get new texts, so flipping through a list costs little.
final class InfoPanel: NSScrollView {
    private var shown: (image: ObjectIdentifier, loaded: Bool, version: UInt)?
    private var waiting = false, lastUpdate: CFTimeInterval = 0
    private weak var latest: LCImage?
    private static let disk = DispatchQueue(label: "lucent.info", qos: .utility)

    private let name = InfoPanel.text(size: 15, weight: .semibold), type = InfoPanel.text(color: .secondaryLabelColor)
    private let pixels = InfoPanel.text(size: 20, weight: .semibold), proportions = InfoPanel.text(color: .secondaryLabelColor)
    private let camera = InfoPanel.text(weight: .medium), lens = InfoPanel.text(color: .secondaryLabelColor)
    private let taken = InfoPanel.text(), profile = InfoPanel.text(), depth = InfoPanel.text(color: .secondaryLabelColor)
    private let folder = InfoPanel.text(), modified = InfoPanel.text(color: .secondaryLabelColor), place = InfoPanel.text()
    private let shutter = Cell("timer", "Shutter"), aperture = Cell("camera.aperture", "Aperture"), iso = Cell("light.max", "ISO")
    private let focal = Cell("arrow.left.and.right", "Focal length"), bias = Cell("plusminus", "Exposure bias"), focal35 = Cell("viewfinder", "In 35 mm")
    private var sizeCard: NSView!, cameraCard: NSView!, takenCard: NSView!, colorCard: NSView!, fileCard: NSView!, placeCard: NSView!
    private var cells: NSView!, all: NSStackView!
    private let disclosure = NSButton()
    let details = GrowingText.make()
    private var attributes: [LCAttribute] = []
    /// Set by the window; the button is only there for files on disk.
    var onReveal: (() -> Void)?, onCopyPath: (() -> Void)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        autohidesScrollers = true

        cells = Controls.column([Controls.row([shutter, aperture, iso]), Controls.row([focal, bias, focal35])], spacing: 10)
        sizeCard = Self.card("aspectratio", "Size", [pixels, proportions])
        cameraCard = Self.card("camera", "Camera", [camera, lens, cells])
        takenCard = Self.card("calendar", "Taken", [taken])
        colorCard = Self.card("paintpalette", "Color", [profile, depth])
        let reveal = Controls.icon("folder", "Show in Finder (Opt+Cmd+R)") { [unowned self] in onReveal?() }, copy = Controls.icon("link", "Copy path (Cmd+Shift+C)") { [unowned self] in onCopyPath?() }
        reveal.image = Pictograms.finder
        for b in [copy, reveal] { b.isBordered = false; b.widthAnchor.constraint(equalToConstant: 22).isActive = true }
        fileCard = Self.card("doc", "File", [folder, modified], buttons: [copy, reveal])
        placeCard = Self.card("mappin.and.ellipse", "Location", [place])

        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.setAccessibilityLabel("Everything the file says")
        disclosure.state = Preferences.showsAllMetadata ? .on : .off
        disclosure.onAction { [unowned self] in Preferences.showsAllMetadata = disclosure.state == .on; showDetails() }
        let title = Controls.button("All metadata", tooltip: "Every field the file contains") { [unowned self] in disclosure.performClick(nil) }
        title.isBordered = false
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        details.setAccessibilityLabel("All metadata")
        all = Controls.row([disclosure, title, NSView()], equal: false)

        let column = Controls.column([Controls.column([name, type], spacing: 2), sizeCard, cameraCard, takenCard, colorCard, fileCard, placeCard, all, details], spacing: 10)
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = SidebarView.Flipped()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        documentView = content
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor), content.topAnchor.constraint(equalTo: contentView.topAnchor),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12), column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 10), column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        fill(nil, PhotoFacts())
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Pieces

    private static func text(size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: "")
        t.font = size > 15 ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        t.textColor = color
        t.isSelectable = true
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return t
    }
    private static func card(_ symbol: String, _ title: String, _ views: [NSView], buttons: [NSButton] = []) -> NSView {
        let heading = Controls.row([Controls.mark(symbol, title), Controls.label(title, size: 11, weight: .medium, color: .secondaryLabelColor)] + buttons, equal: false)
        let column = Controls.column([heading] + views, spacing: 3)
        column.setCustomSpacing(6, after: heading)
        for v in views where v is NSStackView { column.setCustomSpacing(10, after: views[max(0, views.firstIndex(of: v)! - 1)]) }
        return Card(column)
    }
    /// A value with its name below, as on the display of a camera.
    private final class Cell: NSStackView {
        let value = Controls.label("", size: 13, weight: .semibold)
        init(_ symbol: String, _ name: String) {
            super.init(frame: .zero)
            value.isSelectable = true
            value.setAccessibilityLabel(name)
            orientation = .vertical
            alignment = .leading
            spacing = 1
            let caption = Controls.label(name, size: 10, color: .secondaryLabelColor)
            for v in [Controls.row([Controls.mark(symbol, name), value], equal: false), caption] as [NSView] { addArrangedSubview(v); v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
        func show(_ text: String) { value.stringValue = text; alphaValue = text.isEmpty ? 0 : 1; setAccessibilityElement(!text.isEmpty) } // keeps its place, so the others do not jump
    }

    // MARK: - Content

    /// At most ten updates a second, so flipping through a list does not lay out every metadata tree on the way.
    func show(_ image: LCImage?) {
        latest = image
        let since = CACurrentMediaTime() - lastUpdate
        guard since < 0.1 else { update(image); return }
        guard !waiting else { return }
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 - since) { [weak self] in
            guard let self else { return }
            waiting = false
            update(latest)
        }
    }
    private func update(_ image: LCImage?) {
        lastUpdate = CACurrentMediaTime()
        let key = image.map { (ObjectIdentifier($0), $0.loaded, $0.version) }
        if let key, let shown, key == shown { return }
        shown = key
        guard let image else { turn.next(); waitsForDisk = false; fill(nil, PhotoFacts()); return }
        // The core knows name, size and channels at once. The file is asked aside: it answers within milliseconds, and nothing flickers from image to
        // image. When the disk is asleep, the facts of the last image go away instead of standing under another name.
        if waitsForDisk { fill(image, PhotoFacts()) } else { basics(image) } // the last question is still open: what stands there is older still
        waitsForDisk = true
        turn.next()
        let mine = turn.value
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if let self, let key, let shown, key == shown, answered.map({ $0 == key }) != true { fill(image, PhotoFacts()) }
        }
        let path = image.path
        Self.disk.async { [weak self] in
            guard let turn = self?.turn, turn.value == mine else { return } // flipped past already
            let facts = PhotoFacts(path: path)
            DispatchQueue.main.async {
                guard let self, let key, self.shown.map({ $0 == key }) == true else { return }
                self.answered = key
                self.waitsForDisk = false
                self.fill(image, facts)
            }
        }
    }
    private(set) var facts = PhotoFacts()
    private var waitsForDisk = false
    private let turn = Turn()
    private final class Turn: @unchecked Sendable { // number of the newest question; read on the disk queue
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func next() { lock.withLock { n += 1 } }
    }
    private var answered: (image: ObjectIdentifier, loaded: Bool, version: UInt)?

    private func put(_ t: NSTextField, _ s: String) { t.stringValue = s; t.isHidden = s.isEmpty }
    private func basics(_ image: LCImage?) {
        let size = image?.displayWindow.size ?? .zero
        put(name, image.map { ($0.name as NSString).lastPathComponent } ?? "No image")
        put(pixels, "\(Int(size.width)) \u{00D7} \(Int(size.height))")
        put(proportions, PhotoFacts.proportions(size))
        put(depth, image.map(Self.channels) ?? "")
        put(folder, (((image?.path ?? "") as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
        sizeCard.isHidden = image == nil
        colorCard.isHidden = image == nil
    }

    private func fill(_ image: LCImage?, _ new: PhotoFacts) {
        facts = new
        basics(image)
        let size = image?.displayWindow.size ?? .zero, file = image.map { $0.path.hasPrefix("/") } == true && new.bytes != nil
        put(type, image == nil ? "Open one with Cmd+O, or drop it on the window." : new.type)
        put(proportions, [PhotoFacts.proportions(size), new.bytes.map(PhotoFacts.size) ?? ""].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  "))
        put(camera, new.camera)
        put(lens, new.lens)
        for (cell, text) in [(shutter, new.shutter), (aperture, new.aperture), (iso, new.iso), (focal, new.focal), (bias, new.bias), (focal35, new.focal35)] { cell.show(text) }
        cells.isHidden = !new.hasExposure
        put(taken, new.taken)
        put(profile, new.profile.isEmpty ? "No color profile in the file" : new.profile)
        put(depth, [new.depth, image.map(Self.channels) ?? ""].filter { !$0.isEmpty }.joined(separator: "  \u{00B7}  "))
        put(modified, new.modified.isEmpty ? "" : "Changed " + new.modified)
        put(place, new.place)
        cameraCard.isHidden = new.camera.isEmpty && new.lens.isEmpty && !new.hasExposure
        takenCard.isHidden = new.taken.isEmpty
        fileCard.isHidden = !file
        placeCard.isHidden = new.place.isEmpty
        attributes = image?.attributes ?? []
        all.isHidden = !attributes.contains(where: Self.says)
        showDetails()
    }
    private static func channels(_ image: LCImage) -> String {
        guard let first = image.channelGroups.first else { return "" }
        let more = image.channelGroups.count - 1
        return "channels " + first.replacingOccurrences(of: ",", with: " ") + (more == 0 ? "" : more == 1 ? " and one more group" : " and \(more) more groups")
    }
    private func showDetails() {
        let open = disclosure.state == .on && !all.isHidden
        details.isHidden = !open
        details.show(open ? Self.compose(attributes) : NSAttributedString())
    }
    var showsDetails: Bool {
        get { disclosure.state == .on }
        set { disclosure.state = newValue ? .on : .off; showDetails() }
    }

    // MARK: - All metadata

    private static let keyWidth: CGFloat = 112, indent: CGFloat = 8, deepestIndent = 6
    private static func says(_ n: LCAttribute) -> Bool { !PhotoFacts.saysNothing(n.value) || n.children.contains(where: says) }
    static func compose(_ attributes: [LCAttribute]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func line(_ s: String, color: NSColor, before: CGFloat) {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = 2
            out.append(NSAttributedString(string: s + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color, .paragraphStyle: p]))
        }
        func row(_ key: String, _ value: String, level: Int) {
            let left = CGFloat(min(level, deepestIndent)) * indent, font = NSFont.systemFont(ofSize: 11)
            let p = NSMutableParagraphStyle()
            p.tabStops = [NSTextTab(textAlignment: .left, location: keyWidth)]
            p.firstLineHeadIndent = left
            p.headIndent = keyWidth
            p.paragraphSpacing = 3
            // A long key gets its own line, the value goes below it in the value column.
            let wide = left + (key as NSString).size(withAttributes: [.font: font]).width > keyWidth - 6
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "\u{2028}")
            out.append(NSAttributedString(string: key + (wide ? "\u{2028}" : "\t"), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]))
            out.append(NSAttributedString(string: clean + "\n", attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: p]))
        }
        func tree(_ node: LCAttribute, level: Int) {
            guard says(node) else { return }
            if node.value.isEmpty && !node.children.isEmpty { line(PhotoFacts.readable(node.name), color: .secondaryLabelColor, before: 4) } else { row(PhotoFacts.readable(node.name), node.value, level: level) }
            node.children.forEach { tree($0, level: level + 1) }
        }
        let names = ["0": "Basic tags", "1": "Preview in the file"] // the numbers of the first two directories
        for tab in attributes where says(tab) {
            for section in tab.children where says(section) {
                line(section.name.isEmpty || section.name == tab.name ? tab.name : tab.name + ": " + (names[section.name] ?? section.name), color: .labelColor, before: out.length == 0 ? 0 : 12)
                if section.children.isEmpty { row(PhotoFacts.readable(section.name), section.value, level: 0) }
                section.children.forEach { tree($0, level: 0) }
            }
        }
        return out
    }

    /// Text that is as tall as it needs to be, for a stack of views. All of it can be selected and copied.
    final class GrowingText: NSTextView {
        static func make() -> GrowingText {
            let t = GrowingText(frame: .zero)
            t.isEditable = false
            t.isSelectable = true
            t.drawsBackground = false
            t.isVerticallyResizable = false
            t.textContainerInset = .zero
            t.textContainer?.lineFragmentPadding = 0
            t.textContainer?.widthTracksTextView = true
            return t
        }

        func show(_ text: NSAttributedString) {
            textStorage?.setAttributedString(text)
            invalidateIntrinsicContentSize()
        }
        override var intrinsicContentSize: NSSize {
            guard let l = layoutManager, let c = textContainer else { return .zero }
            l.ensureLayout(for: c)
            return NSSize(width: NSView.noIntrinsicMetric, height: ceil(l.usedRect(for: c).height))
        }
        override func setFrameSize(_ size: NSSize) {
            let old = frame.width
            super.setFrameSize(size)
            if size.width != old { invalidateIntrinsicContentSize() }
        }
    }
}
