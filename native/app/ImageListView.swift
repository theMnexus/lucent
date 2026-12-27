import Cocoa

/// The open images with a small picture each, folder by folder. Rows draw themselves, so thousands of them cost only what is visible.
final class ImageListView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let rowHeight: CGFloat = 46, smallRowHeight: CGFloat = 25, headHeight: CGFloat = 30, stripWidth: CGFloat = 12, slotWidth: CGFloat = 26
    let thumbnails = Thumbnails()
    /// Names only, for long lists.
    var smallRows = false {
        didSet {
            guard smallRows != oldValue else { return }
            endEditing(commit: true)
            table.rowHeight = smallRows ? Self.smallRowHeight : Self.rowHeight
            table.reloadData()
            selectionChanged()
        }
    }
    /// The images lie in more than one folder.
    private(set) var hasFolders = false
    struct Head: Equatable { let title: String, count: Int }
    /// For the first row of each folder: what stands above it. Part of that row, so that row numbers stay those of the session.
    /// Empty with one folder, and when the folders are mixed (sorted into groups, dragged): then each row says its own.
    private(set) var heads: [Int: Head] = [:]
    /// The one image under the pointer. Kept here and not in the rows: a row that scrolls or changes under the pointer gets no message and would stay lit.
    private(set) weak var hovered: LCImage?
    /// Where the pointer is in the window; nil outside the list.
    var pointer: NSPoint? { didSet { updateHover() } }
    let session: LCSession
    let table = Table()
    private(set) var rows: [LCRow] = []
    private var syncing = false
    private var editor: NSTextField?
    private var editedImage: LCImage?
    private weak var draggedImage: LCImage?
    private static let dragType = NSPasteboard.PasteboardType("io.themnexus.lucent.row")

    init(session: LCSession) {
        self.session = session
        super.init(frame: .zero)
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        autohidesScrollers = true
        let column = NSTableColumn(identifier: .init("image"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none // rows show selection and reference themselves
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.list = self
        table.registerForDraggedTypes([Self.dragType, .fileURL])
        table.setAccessibilityLabel("Images")
        documentView = table
        thumbnails.onReady = { [weak self] key in
            self?.table.enumerateAvailableRowViews { _, i in if let v = self?.view(at: i), let image = v.row?.image, Thumbnails.key(image) == key { v.needsDisplay = true } }
        }
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: - Under the pointer

    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); pointer = event.locationInWindow }
    override func mouseMoved(with event: NSEvent) { pointer = event.locationInWindow }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); pointer = nil }
    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window) }
        if let new { NotificationCenter.default.addObserver(self, selector: #selector(lostKey), name: NSWindow.didResignKeyNotification, object: new) }
    }
    @objc private func lostKey() { pointer = nil } // a window behind others is not told when the pointer leaves
    /// The row at a point of the window; nil on the title of a folder.
    func row(under p: NSPoint) -> Int? {
        guard contentView.bounds.contains(contentView.convert(p, from: nil)) else { return nil }
        let q = table.convert(p, from: nil), i = table.row(at: q)
        return rows.indices.contains(i) && q.y >= body(ofRow: i).minY ? i : nil
    }
    private func updateHover() {
        let i = pointer.flatMap(row(under:)), image = i.map { rows[$0].image }
        if image !== hovered {
            let old = hovered
            hovered = image
            table.enumerateAvailableRowViews { _, i in if let v = self.view(at: i), let shown = v.row?.image, shown === old || shown === image { v.needsDisplay = true } }
        }
        if let i, let v = view(at: i), v.toolTip == nil { v.toolTip = rows[i].image.details } // lists all channels: made only when the pointer comes here
    }

    private func view(at i: Int) -> RowView? { table.view(atColumn: 0, row: i, makeIfNecessary: false) as? RowView }
    @objc private func scrolled() {
        let range = table.rows(in: table.visibleRect)
        thumbnails.forget(except: Set((range.lowerBound..<range.upperBound).filter(rows.indices.contains).map { Thumbnails.key(rows[$0].image) }))
        updateHover()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Updates

    func rowsChanged() {
        let old = rows, oldHeads = Set(heads.keys)
        rows = session.visibleRows
        findFolders()
        if editor != nil { // the list may change while a name is being typed: the field moves with its row
            if let i = rows.firstIndex(where: { $0.image === editedImage }) { DispatchQueue.main.async { [weak self] in if let self { editor?.frame = editorFrame(i) } } } else { endEditing(commit: false) }
        }
        syncing = true
        if old.count == rows.count { // same length: only what is on screen has to be drawn again
            table.enumerateAvailableRowViews { _, i in (self.table.view(atColumn: 0, row: i, makeIfNecessary: false) as? RowView)?.row = self.rows[i] }
            table.noteNumberOfRowsChanged()
            let moved = oldHeads.symmetricDifference(heads.keys)
            if !moved.isEmpty { NSAnimationContext.runAnimationGroup { $0.duration = 0; table.noteHeightOfRows(withIndexesChanged: IndexSet(moved)) } }
        } else {
            table.reloadData()
        }
        syncing = false
        selectionChanged()
        updateHover()
    }
    private func findFolders() {
        let folders = rows.map { ($0.image.path as NSString).deletingLastPathComponent }, starts = folders.indices.filter { $0 == 0 || folders[$0] != folders[$0 - 1] }, distinct = Set(folders)
        hasFolders = distinct.count > 1
        heads = [:]
        guard hasFolders, starts.count == distinct.count else { return }
        let names = Dictionary(grouping: distinct) { ($0 as NSString).lastPathComponent }
        for (n, i) in starts.enumerated() {
            let end = n + 1 < starts.count ? starts[n + 1] : rows.count, folder = folders[i] as NSString, name = folder.lastPathComponent
            let title = name.isEmpty ? "Not in a folder" : names[name]!.count > 1 ? "\((folder.deletingLastPathComponent as NSString).lastPathComponent) / \(name)" : name // "d077 / raw" where two are called raw
            heads[i] = Head(title: title, count: rows[i..<end].reduce(0) { $0 + 1 + Int($1.hiddenCount) })
        }
    }
    /// The row without the title above it.
    func body(ofRow i: Int) -> NSRect {
        var r = table.rect(ofRow: i)
        if heads[i] != nil { r.origin.y += Self.headHeight; r.size.height -= Self.headHeight }
        return r
    }

    func selectionChanged() {
        let selected = session.pendingImage ?? session.currentImage, index = rows.firstIndex { $0.image === selected }
        syncing = true
        if let index {
            if table.selectedRow != index { table.selectRowIndexes([index], byExtendingSelection: false) }
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
        syncing = false
        table.enumerateAvailableRowViews { _, i in self.table.view(atColumn: 0, row: i, makeIfNecessary: false)?.needsDisplay = true }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { (smallRows ? Self.smallRowHeight : Self.rowHeight) + (heads[row] == nil ? 0 : Self.headHeight) }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? RowView ?? RowView(list: self)
        view.identifier = id
        view.row = rows[row]
        return view
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, rows.indices.contains(table.selectedRow) else { return }
        session.select(rows[table.selectedRow].image)
    }

    func toggleReference(_ image: LCImage) { session.selectReference(session.referenceImage === image ? nil : image) }

    /// Returns true when the click was for the row itself and must not select it.
    fileprivate func handleClick(row: Int, at p: NSPoint, shift: Bool) -> Bool {
        let r = rows[row]
        if p.y < body(ofRow: row).minY { return true } // the title of a folder
        if shift { toggleReference(r.image); return true }
        if hovered === r.image, p.x > table.bounds.width - Self.slotWidth - 6 { (window as? MainWindow)?.controller?.close(image: r.image); return true } // the cross that shows under the pointer
        if r.image.similarityGroup != 0 && p.x < Self.stripWidth { session.toggleGroupCollapsed(r.image.similarityGroup); return true }
        return false
    }

    // MARK: - Dragging rows and files

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        draggedImage = rows[row].image // the list may change during the drag, so the row number is not enough
        let item = NSPasteboardItem()
        item.setString("", forType: Self.dragType)
        return item
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingPasteboard.availableType(from: [Self.dragType]) != nil {
            tableView.setDropRow(row, dropOperation: .above)
            return .move
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if info.draggingPasteboard.availableType(from: [Self.dragType]) != nil {
            guard info.draggingSource as? NSTableView === table else { return false }
            return moveDragged(to: row)
        }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        (window?.windowController as? MainWindowController)?.open(urls)
        return !urls.isEmpty
    }

    func beginDrag(_ image: LCImage) { draggedImage = image }
    func moveDragged(to row: Int) -> Bool {
        guard let image = draggedImage, let from = rows.firstIndex(where: { $0.image === image }) else { return false }
        session.move(image, toRow: min(from < row ? row - 1 : row, rows.count - 1))
        return true
    }

    // MARK: - Rename in place

    func beginRename() {
        guard let image = session.currentImage, let index = rows.firstIndex(where: { $0.image === image }), editor == nil else { return }
        table.scrollRowToVisible(index)
        let field = NSTextField(string: image.caption)
        field.frame = editorFrame(index)
        field.font = .systemFont(ofSize: 12)
        field.delegate = self
        field.setAccessibilityLabel("New name")
        table.addSubview(field)
        editor = field
        editedImage = image
        field.selectText(nil) // starts editing; making it first responder before would end the edit at once
    }
    private func editorFrame(_ i: Int) -> NSRect {
        let row = body(ofRow: i)
        return smallRows ? row.insetBy(dx: 6, dy: 1) : NSRect(x: RowView.textLeft - 4, y: row.midY - 11, width: max(60, row.width - RowView.textLeft - 4), height: 22)
    }
    var isRenaming: Bool { editor != nil }
    func endEditing(commit: Bool) {
        guard let field = editor else { return }
        let image = editedImage
        editor = nil
        editedImage = nil
        let name = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        if commit, let image, name != image.caption { session.renameImage(image, caption: name) }
    }
    func controlTextDidEndEditing(_ obj: Notification) { endEditing(commit: true) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        endEditing(commit: false)
        return true
    }

    final class Table: NSTableView {
        weak var list: ImageListView?
        override var acceptsFirstResponder: Bool { false } // the arrow keys belong to the window, see KeyCommands
        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil), r = row(at: p)
            if (window as? MainWindow)?.isEditingText == true, let c = (window as? MainWindow)?.controller { c.focusPicture() } // a click here ends typing in the search field; this table never takes the keys itself
            if r >= 0, list?.handleClick(row: r, at: p, shift: event.modifierFlags.contains(.shift)) == true { return }
            super.mouseDown(with: event)
        }
        /// Compare the selected image with this one, or stop.
        override func rightMouseDown(with event: NSEvent) {
            if let list, let i = list.row(under: event.locationInWindow) { list.toggleReference(list.rows[i].image) }
        }
    }
}

final class RowView: NSView {
    static let left: CGFloat = 11, picture = NSSize(width: 54, height: 36), textLeft = left + picture.width + 10
    private unowned let list: ImageListView
    private var session: LCSession { list.session }
    var row: LCRow? { didSet { needsDisplay = true; if row?.image !== oldValue?.image { toolTip = nil }; setAccessibilityLabel(row?.image.caption) } }

    init(list: ImageListView) {
        self.list = list
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Golden-ratio hue steps keep neighbouring groups apart in colour.
    static func color(ofGroup group: UInt) -> NSColor {
        let hue = (Double(group) * 0.61803398875).truncatingRemainder(dividingBy: 1), s = 0.75, l = 0.6, v = l + s * min(l, 1 - l)
        return NSColor(hue: hue, saturation: 2 * (1 - l / v), brightness: v, alpha: 1)
    }

    /// What the colours, the bar and the numbers say, in words.
    override func accessibilityValue() -> Any? {
        guard let row else { return nil }
        var facts = ["\(row.number)"]
        if session.currentImage === row.image { facts.append("selected") }
        if session.referenceImage === row.image { facts.append("reference image") }
        if row.image.similarityGroup != 0 { facts.append("group \(row.image.similarityGroup)") }
        if row.hiddenCount > 0 { facts.append("\(row.hiddenCount) more hidden") }
        return facts.joined(separator: ", ")
    }
    override func accessibilityPerformPress() -> Bool { guard let row else { return false }; session.select(row.image); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let image = row?.image else { return nil }
        var actions = [NSAccessibilityCustomAction(name: session.referenceImage === image ? "Clear reference" : "Use as reference") { [session] in session.selectReference(session.referenceImage === image ? nil : image); return true }]
        if image.similarityGroup != 0 { actions.append(NSAccessibilityCustomAction(name: row?.groupCollapsed == true ? "Expand group" : "Collapse group") { [session] in session.toggleGroupCollapsed(image.similarityGroup); return true }) }
        return actions
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let image = row.image, isReference = session.referenceImage === image, isSelected = (session.pendingImage ?? session.currentImage) === image, isHovered = list.hovered === image, small = list.smallRows
        let index = list.table.row(for: self), head = list.heads[index]
        let body = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - (head == nil ? 0 : ImageListView.headHeight))
        if let head { draw(head, isFirst: index == 0) }

        // Soft grounds: the pictures are what should be seen. The ring says it once more, next to the picture itself.
        let ground = NSBezierPath(roundedRect: body.insetBy(dx: 5, dy: 1), xRadius: small ? 6 : 9, yRadius: small ? 6 : 9)
        let sign: NSColor? = isSelected ? .controlAccentColor : isReference ? .systemOrange : nil
        if let sign { sign.withAlphaComponent(isHovered ? 0.3 : 0.24).setFill(); ground.fill() } else if isHovered { NSColor.labelColor.withAlphaComponent(0.07).setFill(); ground.fill() }

        if image.similarityGroup != 0 { // one line down the whole group
            Self.color(ofGroup: image.similarityGroup).setFill()
            NSRect(x: 0, y: 0, width: 3, height: body.height).fill()
        }

        // On the right, in a place of its own so that names never jump: the cross under the pointer, else the sign of the reference, else the number for the digit keys.
        let slot = NSPoint(x: bounds.width - 5 - ImageListView.slotWidth / 2, y: body.midY)
        if isHovered { symbol("xmark.circle.fill", size: 13, color: .secondaryLabelColor, at: slot) } else if isReference { symbol("square.split.2x1.fill", size: 12, color: .systemOrange, at: slot) } else if row.number <= 9 {
            let n = NSAttributedString(string: "\(row.number)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: isSelected ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor]), size = n.size()
            n.draw(at: NSPoint(x: slot.x - size.width / 2, y: slot.y - size.height / 2))
        }

        let left = small ? Self.left + 2 : Self.textLeft, room = max(0, slot.x - ImageListView.slotWidth / 2 - left - (small && row.hiddenCount > 0 ? 28 : 0))
        let folder = list.hasFolders && list.heads.isEmpty ? ((image.path as NSString).deletingLastPathComponent as NSString).lastPathComponent : ""
        let lines = small || !folder.isEmpty ? 1 : 2, name = Self.name(of: row, lines: lines)
        let height = min(ceil(name.boundingRect(with: NSSize(width: room, height: 1000), options: .usesLineFragmentOrigin).height), lines == 1 ? 15 : 30)
        func write(_ text: NSAttributedString, _ y: CGFloat, _ h: CGFloat) { text.draw(with: NSRect(x: left, y: y, width: room, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
        if small || folder.isEmpty { write(name, body.midY - height / 2, height) } else {
            write(name, body.midY + 1, height)
            write(NSAttributedString(string: folder, attributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: Self.cut]), body.midY - 15, 14)
        }
        if small { if row.hiddenCount > 0 { badge(row.hiddenCount, at: NSPoint(x: slot.x - ImageListView.slotWidth / 2, y: body.midY)) }; return }
        let frame = NSRect(x: Self.left, y: body.midY - Self.picture.height / 2, width: Self.picture.width, height: Self.picture.height)
        drawPicture(list.thumbnails.entry(for: image), in: frame, ring: sign)
        if row.hiddenCount > 0 { badge(row.hiddenCount, at: NSPoint(x: frame.maxX - 3, y: frame.minY + 10)) }
    }
    /// The folder above its first image, with a hair line to the folder before.
    private func draw(_ head: ImageListView.Head, isFirst: Bool) {
        let y = bounds.maxY - ImageListView.headHeight
        if !isFirst { NSColor.separatorColor.setFill(); NSRect(x: Self.left, y: bounds.maxY - 4, width: bounds.width - Self.left * 2, height: 1).fill() }
        let count = NSAttributedString(string: "\(head.count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor]), size = count.size()
        let right = bounds.width - 5 - ImageListView.slotWidth / 2 + size.width / 2 // in line with the numbers below
        count.draw(at: NSPoint(x: right - size.width, y: y + 5))
        NSAttributedString(string: head.title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: Self.cut])
            .draw(with: NSRect(x: Self.left + 1, y: y + 5, width: max(0, right - size.width - Self.left - 8), height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static let cut: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingMiddle; return p }()
    private static let wrap: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byWordWrapping; return p }()
    /// The name the user gave, or the file name with a quiet ending. Long names take a second line; what tells two versions apart often stands at the end.
    static func name(of row: LCRow, lines: Int = 1) -> NSAttributedString {
        let name = (row.image.caption as NSString).lastPathComponent as NSString, dot = name.range(of: ".", options: .backwards), stem = dot.location == NSNotFound || dot.location == 0 ? name.length : dot.location
        let text = NSMutableAttributedString(string: name as String, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: lines == 1 ? cut : wrap])
        text.addAttributes([.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor], range: NSRange(location: stem, length: name.length - stem))
        return text
    }

    private func drawPicture(_ entry: Thumbnails.Entry?, in frame: NSRect, ring: NSColor?) {
        defer { if let ring { ring.setStroke(); let p = NSBezierPath(roundedRect: frame.insetBy(dx: -1, dy: -1), xRadius: 6, yRadius: 6); p.lineWidth = 2; p.stroke() } }
        guard let picture = entry?.picture, let context = NSGraphicsContext.current?.cgContext else {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
            symbol("photo", size: 13, color: .tertiaryLabelColor, at: NSPoint(x: frame.midX, y: frame.midY))
            return
        }
        // Fills its frame; what sticks out is cut off, so all rows look alike.
        let w = CGFloat(picture.width), h = CGFloat(picture.height), scale = max(frame.width / w, frame.height / h), size = CGSize(width: w * scale, height: h * scale)
        context.saveGState()
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.clip()
        context.interpolationQuality = .medium
        context.draw(picture, in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5).stroke()
    }
    /// How many more stand behind the row of a collapsed group.
    private func badge(_ n: UInt, at corner: NSPoint) {
        let text = NSAttributedString(string: "+\(n)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white]), size = text.size(), box = NSRect(x: corner.x - size.width - 8, y: corner.y - 7, width: size.width + 8, height: 14)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
        text.draw(at: NSPoint(x: box.minX + 4, y: box.midY - size.height / 2))
    }
    private static var signs: [String: NSImage] = [:]
    private func symbol(_ name: String, size: CGFloat, color: NSColor, at c: NSPoint) {
        let key = "\(name) \(size) \(color)"
        let picture = Self.signs[key] ?? { let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium).applying(.init(paletteColors: [color]))) ?? NSImage(); Self.signs[key] = i; return i }()
        picture.draw(in: NSRect(x: c.x - picture.size.width / 2, y: c.y - picture.size.height / 2, width: picture.size.width, height: picture.size.height))
    }
}
