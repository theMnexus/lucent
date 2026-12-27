import Cocoa

/// One thing drawn on a picture. Positions and sizes are pixels of the image, from the top left corner of its display window. The screen and the
/// exported file are drawn by the same function, so both show the same.
struct Mark: Equatable {
    enum Kind: Int, CaseIterable { case arrow, line, rectangle, ellipse, pen, highlighter, text, number, redact }
    var kind: Kind
    var points: [CGPoint] // pen and highlighter: the whole stroke; text: top left; number: centre; everything else: start and end
    var color: NSColor
    var size: CGFloat // line width; text and numbers grow with it
    var text = ""

    private var fontSize: CGFloat { size * 6 }
    private var radius: CGFloat { size * 4 }
    private var lineWidth: CGFloat { kind == .highlighter ? size * 5 : size }
    var box: CGRect { CGRect(x: min(points[0].x, points.last!.x), y: min(points[0].y, points.last!.y), width: abs(points[0].x - points.last!.x), height: abs(points[0].y - points.last!.y)) }
    static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .semibold) }

    /// Black or white, whichever can be told apart from the colour.
    private var contrast: NSColor {
        let c = color.usingColorSpace(.sRGB) ?? .black
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.6 ? .black : .white
    }
    private func string(_ s: String, _ color: NSColor, size: CGFloat, outline: CGFloat = 0) -> NSAttributedString {
        var a: [NSAttributedString.Key: Any] = [.font: Self.font(size), .foregroundColor: color]
        if outline > 0 { a[.strokeWidth] = outline; a[.strokeColor] = color }
        return NSAttributedString(string: s, attributes: a)
    }

    /// The line, without the arrow head.
    private var path: CGPath {
        let p = CGMutablePath()
        switch kind {
        case .rectangle, .redact: p.addRect(box)
        case .ellipse: p.addEllipse(in: box)
        case .pen, .highlighter:
            p.move(to: points[0])
            if points.count < 3 { p.addLine(to: points.last!); break }
            for i in 1..<points.count - 1 { // through the middle of each step: smooth without moving away from the hand
                p.addQuadCurve(to: CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2), control: points[i])
            }
            p.addLine(to: points.last!)
        case .line: p.move(to: points[0]); p.addLine(to: points[1])
        case .arrow: p.move(to: points[0]); p.addLine(to: arrowHead.base)
        case .text, .number: break
        }
        return p
    }
    private var arrowHead: (base: CGPoint, left: CGPoint, right: CGPoint) {
        let a = points[0], b = points[1], length = max(hypot(b.x - a.x, b.y - a.y), 0.001), head = min(size * 5, length)
        let u = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length), c = CGPoint(x: b.x - u.x * head, y: b.y - u.y * head), w = head * 0.5
        return (CGPoint(x: b.x - u.x * head * 0.8, y: b.y - u.y * head * 0.8), CGPoint(x: c.x - u.y * w, y: c.y + u.x * w), CGPoint(x: c.x + u.y * w, y: c.y - u.x * w))
    }

    /// The context's origin is the top left corner of the display window, y points down, one unit is one image pixel.
    func draw(in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setLineWidth(lineWidth)
        c.setLineCap(kind == .highlighter ? .butt : .round)
        c.setLineJoin(kind == .rectangle ? .miter : .round)
        c.setStrokeColor(color.cgColor)
        c.setFillColor(color.cgColor)
        switch kind {
        case .redact: // solid, so nothing under it can be recovered from the exported file
            c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            c.fill(box.integral)
        case .highlighter:
            c.setAlpha(0.4)
            c.addPath(path)
            c.strokePath()
        case .arrow:
            c.addPath(path)
            c.strokePath()
            let h = arrowHead
            c.addLines(between: [points[1], h.left, h.right])
            c.closePath()
            c.fillPath()
        case .text, .number:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            if kind == .text {
                string(text, contrast, size: fontSize, outline: 14).draw(at: points[0]) // an outline keeps it readable on any photo
                string(text, color, size: fontSize).draw(at: points[0])
            } else {
                let circle = CGRect(x: points[0].x - radius, y: points[0].y - radius, width: 2 * radius, height: 2 * radius)
                c.fillEllipse(in: circle)
                c.setStrokeColor(contrast.cgColor)
                c.setLineWidth(size * 0.5)
                c.strokeEllipse(in: circle.insetBy(dx: size * 0.25, dy: size * 0.25))
                let s = string(text, contrast, size: radius * (text.count > 2 ? 0.8 : 1.15)), t = s.size()
                s.draw(at: CGPoint(x: points[0].x - t.width / 2, y: points[0].y - t.height / 2))
            }
            NSGraphicsContext.restoreGraphicsState()
        default:
            c.addPath(path)
            c.strokePath()
        }
    }

    /// Everything the mark covers.
    var bounds: CGRect {
        switch kind {
        case .text: return CGRect(origin: points[0], size: string(text, color, size: fontSize).size())
        case .number: return CGRect(x: points[0].x - radius, y: points[0].y - radius, width: 2 * radius, height: 2 * radius)
        case .redact: return box.integral
        case .arrow: let h = arrowHead; return CGRect.of(points + [h.left, h.right]).insetBy(dx: -size / 2, dy: -size / 2)
        default: return CGRect.of(points).insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
    }

    /// `near`: how far away a click still counts, in image pixels.
    func contains(_ p: CGPoint, near: CGFloat) -> Bool {
        switch kind {
        case .text, .number, .redact: return bounds.insetBy(dx: -near, dy: -near).contains(p)
        default: return path.copy(strokingWithWidth: max(lineWidth, 0.01) + 2 * near, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(p)
        }
    }

    mutating func move(dx: CGFloat, dy: CGFloat) { points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }

    /// Points that can be dragged to change the shape: both ends of a line, the four corners of a box.
    var handles: [CGPoint] {
        switch kind {
        case .line, .arrow: return points
        case .rectangle, .ellipse, .redact: return (0..<4).map { CGPoint(x: points[$0 & 1].x, y: points[$0 >> 1].y) }
        default: return []
        }
    }
    mutating func drag(handle: Int, to p: CGPoint) {
        if kind == .line || kind == .arrow { points[handle] = p } else { points[handle & 1].x = p.x; points[handle >> 1].y = p.y }
    }

    /// Too small to be meant: a click without a drag.
    func isEmpty(below smallest: CGFloat) -> Bool {
        switch kind {
        case .text: return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .number, .pen, .highlighter: return false
        default: return max(box.width, box.height) < smallest
        }
    }
}

private extension CGRect {
    static func of(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

/// The marks of one image, with their history. The image file is never changed.
final class Drawing {
    private(set) var marks: [Mark] = []
    private var past: [[Mark]] = [], future: [[Mark]] = []
    /// Drawn, and neither copied nor saved since.
    var isUnsaved = false

    /// These marks were saved or copied. What was drawn meanwhile is still unsaved.
    func wasKept(_ kept: [Mark]) { if kept == marks { isUnsaved = false } }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    func change(_ edit: (inout [Mark]) -> Void) {
        let old = marks
        edit(&marks)
        guard marks != old else { return }
        past.append(old)
        future = []
        isUnsaved = !marks.isEmpty
    }
    /// Steps of one drag: only `finish` makes them one entry in the history.
    func preview(_ edit: (inout [Mark]) -> Void) { edit(&marks) }
    func finish(from old: [Mark]) { let new = marks; marks = old; change { $0 = new } }
    func undo() { if let m = past.popLast() { future.append(marks); marks = m; isUnsaved = !m.isEmpty } }
    func redo() { if let m = future.popLast() { past.append(marks); marks = m; isUnsaved = !m.isEmpty } }

    /// Puts the reference left of the divider and the drawings on a finished picture. `origin`: the picture's top left pixel, counted from the
    /// display window's corner. `before`: reference, its place in the picture, and the column where the picture takes over. Any thread.
    static func compose(_ image: CGImage, marks: [Mark], origin: CGPoint, before: (image: CGImage?, place: CGPoint, until: CGFloat)? = nil) -> CGImage? {
        let w = image.width, h = image.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let before {
            let left = CGRect(x: 0, y: 0, width: before.until, height: CGFloat(h))
            c.saveGState()
            c.clip(to: left)
            c.clear(left)
            c.setFillColor(.black) // where the reference has nothing, as on screen
            if before.image == nil { c.fill(left) }
            if let b = before.image { c.draw(b, in: CGRect(x: before.place.x, y: CGFloat(h) - before.place.y - CGFloat(b.height), width: CGFloat(b.width), height: CGFloat(b.height))) }
            c.restoreGState()
            let line = max(1, (CGFloat(w) / 1000).rounded())
            c.setFillColor(.white)
            c.fill(CGRect(x: before.until - line / 2, y: 0, width: line, height: CGFloat(h)))
        }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: 1, y: -1)
        c.translateBy(x: -origin.x, y: -origin.y)
        for m in marks { m.draw(in: c) }
        return c.makeImage()
    }
}
