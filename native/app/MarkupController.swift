import Cocoa

/// Drawing on the picture: which tool, which mark is selected, and what mouse and keys do while the drawing bar is open.
final class MarkupController: NSObject, NSTextFieldDelegate {
    /// nil: move and change what is there.
    typealias Tool = Mark.Kind?
    static let tools: [(tool: Tool, key: KeyCommands.Key, symbol: String, name: String)] = [
        (nil, .v, "cursorarrow", "Move and change (V)"), (.arrow, .a, "arrow.up.right", "Arrow (A)"), (.line, .l, "line.diagonal", "Line (L)"), (.rectangle, .r, "rectangle", "Rectangle (R)"),
        (.ellipse, .e, "circle", "Ellipse (E)"), (.pen, .d, "scribble", "Pen (D)"), (.highlighter, .m, "highlighter", "Highlighter (M)"), (.text, .t, "textformat", "Text (T)"),
        (.number, .c, "1.circle", "Numbers, counting up (C)"), (.redact, .p, "rectangle.fill", "Cover with a black box (P)")]
    static let colors: [(NSColor, String)] = [(NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1), "Red"), (NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1), "Yellow"), (NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1), "Green"),
                                              (NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1), "Blue"), (NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), "White"), (NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), "Black")]
    static let sizes: [CGFloat] = [2.5, 4.5, 8] // points on screen at the moment of drawing

    unowned let canvas: CanvasView
    private let session: LCSession
    private let drawings = NSMapTable<LCImage, Drawing>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    /// The bar shows tool, colour, size and history.
    var onChange: (() -> Void)?

    init(canvas: CanvasView) {
        self.canvas = canvas
        session = canvas.session
        super.init()
        tool = Preferences.markTool.map { Mark.Kind(rawValue: $0) } ?? .arrow
        color = Self.colors[min(max(Preferences.markColor, 0), Self.colors.count - 1)].0
        size = min(max(Preferences.markSize, 0), Self.sizes.count - 1)
    }

    var isActive = false { didSet { if !isActive { endPress(); finishText(); selected = nil }; changed() } }
    private(set) var tool: Tool = .arrow
    private(set) var color = NSColor.red
    private(set) var size = 1
    private(set) var selected: Int?
    private var press: Press?
    private var field: NSTextField?
    private var editedText: Int?
    // Text belongs to the picture and the zoom it was begun with, whatever is on screen when it ends.
    private var typedDrawing: Drawing?, typedSize: CGFloat = 0

    func drawing(of image: LCImage?) -> Drawing? { image.flatMap { drawings.object(forKey: $0) } }
    var current: Drawing? { drawing(of: session.currentImage) }
    private func currentOrNew() -> Drawing? {
        guard let image = session.currentImage else { return nil }
        if let d = drawings.object(forKey: image) { return d }
        let d = Drawing()
        drawings.setObject(d, forKey: image)
        return d
    }
    /// Images with drawings that were neither copied nor saved.
    func unsaved(among images: [LCImage]) -> Int { finishText(); return images.filter { drawing(of: $0)?.isUnsaved == true }.count }

    var unsavedCount: Int { finishText(); return (drawings.keyEnumerator().allObjects as? [LCImage] ?? []).filter { !$0.closed && drawings.object(forKey: $0)?.isUnsaved == true }.count }

    private func changed() {
        canvas.updateOverlay()
        onChange?()
    }

    // MARK: - Tool, colour, size. With a mark selected they change that mark.

    func choose(tool: Tool) { endPress(); finishText(); self.tool = tool; if tool != nil { selected = nil }; Preferences.markTool = tool?.rawValue ?? -1; changed() }
    func choose(color: NSColor) {
        self.color = color
        if let i = Self.colors.firstIndex(where: { $0.0 == color }) { Preferences.markColor = i }
        edit { $0.color = color }
        field?.textColor = color
        changed()
    }
    func choose(size: Int) {
        self.size = size
        Preferences.markSize = size
        let pixels = sizeInPixels
        edit { $0.size = pixels }
        changed()
    }
    private func edit(_ change: (inout Mark) -> Void) { endPress(); if let i = selected, let d = current, d.marks.indices.contains(i) { d.change { change(&$0[i]) } } }

    @objc func undo() { step { $0.undo() } }
    @objc func redo() { step { $0.redo() } }
    private func step(_ run: (Drawing) -> Void) { endPress(); finishText(); selected = nil; if let d = current { run(d) }; changed() }
    func removeSelected() { endPress(); finishText(); guard let i = selected, let d = current, d.marks.indices.contains(i) else { return }; selected = nil; d.change { $0.remove(at: i) }; changed() }
    func removeAll() { endPress(); finishText(); selected = nil; current?.change { $0.removeAll() }; changed() }
    /// Another image is on screen, or it was closed.
    func imageChanged() { endPress(); finishText(); selected = nil; changed() }

    // MARK: - Places

    /// From image pixels, counted from the display window's corner, to points of the canvas.
    private var matrix: CanvasMatrix? {
        guard let image = session.currentImage else { return nil }
        return canvas.transform.displayWindowToNanogui(CanvasView.geometry(image), currentDisplayWindow: image.displayWindow) * .translate(image.displayWindow.origin)
    }
    private func place(_ point: CGPoint) -> CGPoint? { matrix?.inverted.applying(point) }
    private var pointsPerPixel: CGFloat { max(CGFloat(matrix?.a ?? 1), 1e-6) }
    var sizeInPixels: CGFloat { Self.sizes[size] / pointsPerPixel }
    private static let grab: CGFloat = 7 // points around a handle or line that still count as on it

    // MARK: - Mouse

    private struct Press { enum Kind { case draw, move, handle(Int), pan }; var kind: Kind; var from: CGPoint; var before: [Mark]; let drawing: Drawing; var moved = false }

    /// Returns false when the canvas should move the picture instead.
    func mouseDown(at point: CGPoint, clicks: Int, wasTyping: Bool) -> Bool {
        endPress()
        finishText()
        guard let p = place(point), let d = currentOrNew() else { return false }
        let near = Self.grab / pointsPerPixel
        if let i = selected, d.marks.indices.contains(i), let h = d.marks[i].handles.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= near * 1.3 }) {
            press = Press(kind: .handle(h), from: p, before: d.marks, drawing: d)
            return true
        }
        guard let kind = tool else {
            selected = d.marks.lastIndex { $0.contains(p, near: near) }
            defer { changed() }
            guard let i = selected else { return false }
            if clicks == 2, d.marks[i].kind == .text { type(at: d.marks[i].points[0], editing: i); return true }
            press = Press(kind: .move, from: p, before: d.marks, drawing: d)
            return true
        }
        selected = nil
        switch kind {
        case .text:
            if !wasTyping { type(at: p, editing: nil) } // a click beside the text being typed only finishes it
        case .number:
            let next = (d.marks.filter { $0.kind == .number }.compactMap { Int($0.text) }.max() ?? 0) + 1
            d.change { $0.append(Mark(kind: .number, points: [p], color: color, size: sizeInPixels, text: String(next))) }
        default:
            press = Press(kind: .draw, from: p, before: d.marks, drawing: d)
            d.preview { $0.append(Mark(kind: kind, points: [p, p], color: color, size: sizeInPixels)) }
        }
        changed()
        return true
    }

    func mouseDragged(to point: CGPoint, shift: Bool) {
        guard var now = press, let p = place(point) else { return }
        let d = now.drawing
        if !now.moved, hypot(p.x - now.from.x, p.y - now.from.y) * pointsPerPixel < 2 { return }
        now.moved = true
        press = now
        switch now.kind {
        case .draw:
            d.preview { marks in
                let last = marks.count - 1
                if marks[last].kind == .pen || marks[last].kind == .highlighter {
                    if shift { marks[last].points = [now.from, Self.straightened(p, from: now.from, square: false)] } else { marks[last].points.append(p) }
                } else {
                    marks[last].points[1] = shift ? Self.straightened(p, from: now.from, square: marks[last].kind != .line && marks[last].kind != .arrow) : p
                }
            }
        case .move: if let i = selected { d.preview { $0[i] = now.before[i]; $0[i].move(dx: p.x - now.from.x, dy: p.y - now.from.y) } }
        case .handle(let h): if let i = selected { d.preview { $0[i].drag(handle: h, to: p) } }
        case .pan: break
        }
        canvas.updateOverlay()
    }

    func mouseUp() { if press != nil { endPress(); changed() } }
    /// Whatever ends a drag (the button, Cmd+Z, another image) makes it one step of the history of the picture it began on.
    private func endPress() {
        guard let done = press else { return }
        press = nil
        if case .draw = done.kind, let m = done.drawing.marks.last, m.isEmpty(below: 3 / pointsPerPixel) { done.drawing.preview { $0 = done.before } }
        done.drawing.finish(from: done.before)
    }

    /// Shift: a square, or a line in steps of 45 degrees.
    static func straightened(_ p: CGPoint, from a: CGPoint, square: Bool) -> CGPoint {
        let dx = p.x - a.x, dy = p.y - a.y
        if square { let s = max(abs(dx), abs(dy)); return CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s)) }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * .pi / 4, along = dx * cos(angle) + dy * sin(angle)
        return CGPoint(x: a.x + along * cos(angle), y: a.y + along * sin(angle))
    }

    // MARK: - Keys, asked before all others while drawing

    func keyDown(_ code: UInt16, command: Bool, shift: Bool, option: Bool, control: Bool) -> Bool {
        guard isActive else { return false }
        if code == 51 || code == 117, !option, !control { removeSelected(); return true } // Delete, with or without Cmd
        guard !command, !control, !option, let key = KeyCommands.Key(rawValue: code) else { return false }
        if let t = Self.tools.first(where: { $0.key == key }) { if !shift { choose(tool: t.tool) }; return true }
        switch key {
        case .escape: if selected != nil { selected = nil; changed() } else { isActive = false }
        case .up, .down, .left, .right:
            guard selected != nil else { return false } // the next image, as always
            let step: CGFloat = shift ? 10 : 1
            edit { $0.move(dx: key == .left ? -step : key == .right ? step : 0, dy: key == .up ? -step : key == .down ? step : 0) }
            changed()
        case .home, .end, .pageUp, .pageDown, .equal, .minus, .padPlus, .padMinus, .padEqual, .f5, .slash: return false
        default: break // other letters would change the picture under the pen
        }
        return true
    }

    // MARK: - Typing

    private func type(at p: CGPoint, editing index: Int?) {
        guard let m = matrix, let d = currentOrNew() else { return }
        let old = index.map { d.marks[$0] }
        typedDrawing = d
        typedSize = old?.size ?? sizeInPixels
        let f = NSTextField(string: old?.text ?? "")
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = NSColor(white: 0, alpha: 0.35)
        f.focusRingType = .none
        f.usesSingleLineMode = false
        f.cell?.wraps = false
        f.cell?.isScrollable = false
        f.font = Mark.font(min(max(typedSize * 6 * pointsPerPixel, 6), 400))
        f.textColor = old?.color ?? color
        f.delegate = self
        f.setAccessibilityLabel("Text on the picture")
        let at = m.applying(p)
        f.setFrameOrigin(NSPoint(x: at.x - 2, y: at.y)) // the cell indents its text by two points
        textPlace = p
        field = f
        editedText = index
        fitField()
        canvas.addSubview(f)
        canvas.window?.makeFirstResponder(f)
    }
    private var textPlace = CGPoint.zero
    private func fitField() { if let f = field { let s = f.sizeThatFits(NSSize(width: 10_000, height: 10_000)); f.setFrameSize(NSSize(width: max(s.width + 12, 40), height: s.height)) } }
    func controlTextDidChange(_ note: Notification) { fitField() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { field?.stringValue = editedText.flatMap { i in typedDrawing?.marks[i].text } ?? ""; finishText(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { finishText(); return true } // Opt+Return makes a new line
        return false
    }
    func controlTextDidEndEditing(_ note: Notification) { finishText() }

    /// The mark whose text is in the field is not drawn a second time.
    var typedIndex: Int? { field != nil && typedDrawing === current ? editedText : nil }
    var isTyping: Bool { field != nil }
    func finishText() {
        guard let f = field else { return }
        field = nil // first: removing the field ends editing and would come back here
        let text = f.stringValue, index = editedText, p = textPlace, d = typedDrawing
        editedText = nil
        typedDrawing = nil
        let hadFocus = f.currentEditor() != nil
        f.delegate = nil
        f.removeFromSuperview()
        if hadFocus { canvas.window?.makeFirstResponder(canvas) }
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let i = index {
            d?.change { if $0.indices.contains(i) { if empty { $0.remove(at: i) } else { $0[i].text = text } } }
            if empty, d === current { selected = nil }
        } else if !empty {
            let mark = Mark(kind: .text, points: [p], color: f.textColor ?? color, size: typedSize, text: text)
            d?.change { $0.append(mark) }
        }
        changed()
    }

    // MARK: - On screen

    var hasContent: Bool { current.map { !$0.marks.isEmpty } == true }
    func draw(in c: CGContext) {
        guard let d = current, let m = matrix else { return }
        c.saveGState()
        c.concatenate(CGAffineTransform(a: CGFloat(m.a), b: 0, c: 0, d: CGFloat(m.d), tx: CGFloat(m.tx), ty: CGFloat(m.ty)))
        let view = c.boundingBoxOfClipPath
        for (i, mark) in d.marks.enumerated() where i != typedIndex && mark.bounds.intersects(view) { mark.draw(in: c) }
        c.restoreGState()
        guard isActive, let i = selected, d.marks.indices.contains(i) else { return }
        let b = d.marks[i].bounds, a = m.applying(b.origin), e = m.applying(CGPoint(x: b.maxX, y: b.maxY))
        c.setStrokeColor(NSColor.controlAccentColor.cgColor)
        c.setLineWidth(1)
        if d.marks[i].handles.isEmpty { c.setLineDash(phase: 0, lengths: [4, 3]); c.stroke(CGRect(x: a.x, y: a.y, width: e.x - a.x, height: e.y - a.y).insetBy(dx: -3, dy: -3)); c.setLineDash(phase: 0, lengths: []) }
        c.setFillColor(.white)
        for h in d.marks[i].handles { let p = m.applying(h), r = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8); c.fillEllipse(in: r); c.strokeEllipse(in: r) }
    }
}
