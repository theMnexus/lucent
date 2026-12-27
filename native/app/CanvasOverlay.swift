import Cocoa

/// Window borders, vector graphics sent over the network, drawings, the grid and the divider of the before/after slider. Hidden, and therefore free, while there is nothing to show.
final class CanvasOverlay: NSView {
    unowned var canvas: CanvasView!
    private static let imageColor = NSColor(srgbRed: 0.35, green: 0.35, blue: 0.8, alpha: 1), referenceColor = NSColor(srgbRed: 0.7, green: 0.4, blue: 0.4, alpha: 1)
    private static let cropColor = NSColor(srgbRed: 0.2, green: 0.5, blue: 0.2, alpha: 1), displayColor = NSColor(white: 0.3, alpha: 1)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var showsWindows: Bool {
        guard let image = canvas.session.currentImage else { return false }
        if canvas.borderKeyDown || canvas.session.hasCrop || Self.differ(image.dataWindow, image.displayWindow) { return true }
        guard let reference = canvas.session.referenceImage else { return false }
        return Self.differ(reference.dataWindow, image.dataWindow) || Self.differ(reference.displayWindow, image.displayWindow)
    }
    /// Raw files keep a border of a few pixels around the picture: not worth frames and labels over the photo. B still shows them.
    private static func differ(_ a: CGRect, _ b: CGRect) -> Bool {
        let most = max(b.width, b.height) * 0.01
        return [a.minX - b.minX, a.minY - b.minY, a.maxX - b.maxX, a.maxY - b.maxY].contains { abs($0) > most }
    }

    var hasContent: Bool {
        let session = canvas.session
        guard let image = session.currentImage else { return false }
        return showsWindows || canvas.markup.hasContent || showsGrid || canvas.splitPair != nil || !session.graphicsCommands(for: image).isEmpty || session.referenceImage.map { !session.graphicsCommands(for: $0).isEmpty } == true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = canvas.session.currentImage, let context = NSGraphicsContext.current?.cgContext else { return }
        let matrix = canvas.transform.displayWindowToNanogui(CanvasView.geometry(image), currentDisplayWindow: image.displayWindow)
        if let reference = canvas.session.referenceImage { drawGraphics(of: reference, color: Self.referenceColor, matrix: matrix, context: context) }
        drawGraphics(of: image, color: Self.imageColor, matrix: matrix, context: context)
        if showsWindows { drawWindows(image, matrix: matrix, context: context) }
        if showsGrid { drawGrid(image, matrix: matrix, context: context) }
        canvas.markup.draw(in: context)
        if let pair = canvas.splitPair { drawDivider(before: pair.before, after: pair.after, context: context) }
    }

    // MARK: - Grid and divider

    var showsGrid = Preferences.showsGrid { didSet { Preferences.showsGrid = showsGrid; canvas.updateOverlay() } }

    /// Thirds, each split into four: for level horizons and upright walls.
    private func drawGrid(_ image: LCImage, matrix: CanvasMatrix, context: CGContext) {
        let a = matrix.applying(image.displayWindow.origin), b = matrix.applying(CGPoint(x: image.displayWindow.maxX, y: image.displayWindow.maxY))
        for i in 1..<12 {
            let t = CGFloat(i) / 12, x = (a.x + (b.x - a.x) * t).rounded() + 0.5, y = (a.y + (b.y - a.y) * t).rounded() + 0.5
            context.beginPath()
            context.addLines(between: [CGPoint(x: x, y: a.y), CGPoint(x: x, y: b.y)])
            context.addLines(between: [CGPoint(x: a.x, y: y), CGPoint(x: b.x, y: y)])
            let path = context.path!
            for (color, width) in [(NSColor(white: 0, alpha: i % 4 == 0 ? 0.45 : 0.2), 2.5), (NSColor(white: 1, alpha: i % 4 == 0 ? 0.8 : 0.35), 1)] as [(NSColor, CGFloat)] { // seen on light and dark walls
                context.beginPath(); context.addPath(path); context.setStrokeColor(color.cgColor); context.setLineWidth(width); context.strokePath()
            }
        }
    }

    private func drawDivider(before: LCImage, after: LCImage, context: CGContext) {
        let x = (canvas.divider * bounds.width).rounded(), middle = bounds.midY
        context.setFillColor(NSColor(white: 0, alpha: 0.5).cgColor)
        context.fill(CGRect(x: x - 1.5, y: 0, width: 3, height: bounds.height))
        context.setFillColor(.white)
        context.fill(CGRect(x: x - 0.5, y: 0, width: 1, height: bounds.height))
        context.fillEllipse(in: CGRect(x: x - 11, y: middle - 11, width: 22, height: 22))
        context.setFillColor(NSColor(white: 0.15, alpha: 1).cgColor)
        for side: CGFloat in [-1, 1] { context.addLines(between: [CGPoint(x: x + side * 8, y: middle), CGPoint(x: x + side * 3, y: middle - 4), CGPoint(x: x + side * 3, y: middle + 4)]); context.fillPath() }
        func label(_ image: LCImage, _ role: String, left: Bool) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let text = NSAttributedString(string: role + "  " + (image.caption as NSString).lastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: style])
            let room = (left ? x : bounds.width - x) - 34, width = min(ceil(text.size().width), room)
            guard room > 60 else { return }
            let box = CGRect(x: left ? x - width - 27 : x + 11, y: 10, width: width + 16, height: 22)
            context.setFillColor(NSColor(white: 0, alpha: 0.6).cgColor)
            context.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
            context.fillPath()
            text.draw(with: box.insetBy(dx: 8, dy: 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        label(before, "Reference", left: true)
        label(after, "Selected", left: false)
    }

    // MARK: - Windows

    private struct Border { var window: CGRect; var color: NSColor; var top: Bool; var right: Bool; var name: String }

    private func drawWindows(_ image: LCImage, matrix: CanvasMatrix, context: CGContext) {
        var borders = [Border]()
        if let r = canvas.session.referenceImage {
            if r.dataWindow != image.dataWindow { borders.append(Border(window: r.dataWindow, color: Self.referenceColor, top: r.displayWindow.minY > r.dataWindow.minY, right: true, name: "Reference data window")) }
            if r.displayWindow != image.displayWindow { borders.append(Border(window: r.displayWindow, color: Self.referenceColor, top: r.displayWindow.minY <= r.dataWindow.minY, right: true, name: "Reference display window")) }
        }
        let same = image.dataWindow == image.displayWindow
        if !same { borders.append(Border(window: image.dataWindow, color: Self.imageColor, top: image.displayWindow.minY > image.dataWindow.minY, right: false, name: "Data window")) }
        borders.append(Border(window: image.displayWindow, color: Self.displayColor, top: image.displayWindow.minY <= image.dataWindow.minY, right: false, name: same ? "" : "Display window"))
        if canvas.session.hasCrop { borders.append(Border(window: canvas.session.crop.offsetBy(dx: image.displayWindow.minX, dy: image.displayWindow.minY), color: Self.cropColor, top: false, right: false, name: "Crop")) }

        let line: CGFloat = 3, height: CGFloat = 20
        let placed = borders.map { b -> (Border, CGRect, NSAttributedString, CGFloat) in
            let a = matrix.applying(b.window.origin), c = matrix.applying(CGPoint(x: b.window.maxX, y: b.window.maxY))
            let rect = CGRect(x: a.x, y: a.y, width: c.x - a.x, height: c.y - a.y)
            let text = NSAttributedString(string: b.name, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor(white: 0.95, alpha: 1)])
            return (b, rect, text, max(0, min(1, (rect.width - text.size().width - 5) / 30))) // labels fade out when the window gets too small for them
        }
        for (b, rect, _, alpha) in placed {
            context.setStrokeColor(b.color.withAlphaComponent(alpha).cgColor)
            context.setLineWidth(line)
            context.stroke(rect)
        }
        for (b, rect, text, alpha) in placed where !b.name.isEmpty && alpha > 0 {
            let width = text.size().width + 4 * line
            let box = CGRect(x: b.right ? rect.maxX - width + line / 2 : rect.minX - line / 2, y: rect.minY - (b.top ? height : 0), width: width, height: height)
            context.setAlpha(alpha)
            b.color.setFill()
            box.fill()
            text.draw(at: CGPoint(x: box.minX + 2 * line, y: box.midY - text.size().height / 2))
            context.setAlpha(1)
        }
    }

    // MARK: - Vector graphics (numbers are tev::VgCommand::EType)

    private struct Style { var fill: NSColor; var stroke: NSColor; var width: CGFloat = 3; var font = "sans"; var size: CGFloat = 20; var align = 1 | 64 }

    private func drawGraphics(of image: LCImage, color: NSColor, matrix: CanvasMatrix, context: CGContext) {
        let data = canvas.session.graphicsCommands(for: image)
        guard !data.isEmpty else { return }
        let texts = canvas.session.graphicsText(for: image), scale = CGFloat(matrix.a)
        var style = Style(fill: color, stroke: color), stack = [Style](), path = CGMutablePath(), hasHole = false
        let commands = data.withUnsafeBytes { Array($0.bindMemory(to: LCGraphicsCommand.self)) }
        for (i, command) in commands.enumerated() {
            let v = withUnsafeBytes(of: command.data) { $0.bindMemory(to: Float.self).map { CGFloat($0) } }
            func point(_ k: Int) -> CGPoint { matrix.applying(CGPoint(x: v[k], y: v[k + 1])) }
            func box() -> CGRect { CGRect(origin: point(0), size: CGSize(width: v[2] * scale, height: v[3] * scale)).standardized }
            func paint() -> NSColor { NSColor(srgbRed: v[0], green: v[1], blue: v[2], alpha: v[3]) }
            switch command.type {
            case 0: stack.append(style)
            case 1: if let s = stack.popLast() { style = s }
            case 2: style.fill = paint()
            case 3: context.addPath(path); context.setFillColor(style.fill.cgColor); context.fillPath(using: hasHole ? .evenOdd : .winding)
            case 4: style.stroke = paint()
            case 5: context.addPath(path); context.setStrokeColor(style.stroke.cgColor); context.setLineWidth(style.width); context.strokePath()
            case 6: path = CGMutablePath(); hasHole = false
            case 7: if !path.isEmpty { path.closeSubpath() }
            case 8: hasHole = hasHole || v[0] == 2
            case 10: path.move(to: point(0))
            case 11: path.isEmpty ? path.move(to: point(0)) : path.addLine(to: point(0))
            case 12: if !path.isEmpty { path.addArc(tangent1End: point(0), tangent2End: point(2), radius: v[4] * scale) }
            case 13: path.addArc(center: point(0), radius: v[2] * scale, startAngle: v[3], endAngle: v[4], clockwise: v[5] == 1)
            case 14: if !path.isEmpty { path.addCurve(to: point(4), control1: point(0), control2: point(2)) }
            case 15: path.addEllipse(in: CGRect(x: point(0).x - v[2] * scale, y: point(0).y - v[2] * scale, width: 2 * v[2] * scale, height: 2 * v[2] * scale))
            case 16: path.addEllipse(in: CGRect(x: point(0).x - v[2] * scale, y: point(0).y - v[3] * scale, width: 2 * v[2] * scale, height: 2 * v[3] * scale))
            case 17: if !path.isEmpty { path.addQuadCurve(to: point(2), control: point(0)) }
            case 18: path.addRect(box())
            case 19: Self.addRounded(box(), [v[4], v[4], v[4], v[4]].map { $0 * scale }, to: path)
            case 20: Self.addRounded(box(), [v[4], v[5], v[6], v[7]].map { $0 * scale }, to: path)
            case 21: draw(texts[i], at: point(0), style: style)
            case 22: style.align = Int(v[0])
            case 23: style.font = texts[i]
            case 24: style.size = v[0] * (v[1] == 0 ? scale : 1)
            case 25: style.width = v[0] * (v[1] == 0 ? scale : 1)
            default: break
            }
        }
    }

    /// Corner radii: top left, top right, bottom right, bottom left.
    private static func addRounded(_ r: CGRect, _ radii: [CGFloat], to path: CGMutablePath) {
        let c = radii.map { min(max(0, $0), min(r.width, r.height) / 2) }
        path.move(to: CGPoint(x: r.minX + c[0], y: r.minY))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: c[1])
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: c[2])
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: c[3])
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: c[0])
        path.closeSubpath()
    }

    private func draw(_ text: String, at point: CGPoint, style: Style) {
        guard style.size > 0.5 else { return }
        let bold: NSFont.Weight = style.font.contains("bold") ? .bold : .regular
        let font = style.font.contains("mono") ? NSFont.monospacedSystemFont(ofSize: style.size, weight: bold) : NSFont.systemFont(ofSize: style.size, weight: bold)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: style.fill]), size = string.size()
        let x = style.align & 2 != 0 ? point.x - size.width / 2 : style.align & 4 != 0 ? point.x - size.width : point.x
        let y = style.align & 8 != 0 ? point.y : style.align & 16 != 0 ? point.y - size.height / 2 : style.align & 32 != 0 ? point.y - size.height : point.y - font.ascender
        string.draw(at: CGPoint(x: x, y: y))
    }
}
