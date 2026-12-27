import Cocoa

/// Histogram with logarithmic x axis, drawn only when the numbers change.
final class HistogramView: NSView {
    static let numbers: CGFloat = 29, gap: CGFloat = 6 // height of the numbers below the curves, and the room between
    static let buttonRoom: CGFloat = 36 // on the right of the numbers, for the button that uses them
    private static let help = "How many pixels have which value: dark on the left, bright on the right (logarithmic). The thin line marks 0.\n\nFollows the channels, the comparison and the color space chosen under Colors."
    private(set) var statistics: LCStatistics?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        toolTip = Self.help
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Histogram")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    /// Without numbers for the current view the last histogram stays, faded and without its numbers, until the new one is there.
    private(set) var isStale = false
    func show(_ new: LCStatistics?, waiting: Bool) {
        let next = new ?? (waiting ? statistics : nil), stale = new == nil && next != nil
        guard next !== statistics || stale != isStale else { return }
        statistics = next
        isStale = stale
        alphaValue = stale ? 0.45 : 1
        needsDisplay = true
        let text = new.map { String(format: "Minimum: %.3f\nMean: %.3f\nMaximum: %.3f", $0.minimum, $0.mean, $0.maximum) }
        toolTip = text.map { Self.help + "\n\n" + $0 } ?? Self.help
        setAccessibilityValue(text)
    }

    static func number(_ v: Float) -> String { String(format: v != 0 && (abs(v) < 0.01 || abs(v) >= 1000) ? "%.2e" : "%.3f", v) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor(white: 0, alpha: 0.28).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - Self.numbers - Self.gap), xRadius: 8, yRadius: 8).fill()
        guard let s = statistics, s.channelCount > 0, s.binCount > 1 else { return }
        let bins = s.binCount, w = bounds.width, h = bounds.height - Self.numbers - Self.gap
        context.saveGState()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: 8, yRadius: 8).addClip()
        let values = s.histogram.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, colors = s.colors.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let x = { (bin: Int) -> CGFloat in 2 + CGFloat(bin) * (w - 4) / CGFloat(bins - 1) }
        context.setBlendMode(.plusLighter)
        for c in 0..<s.channelCount {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: h))
            for b in 0..<bins { let v = CGFloat(values[c * bins + b]); path.addLine(to: CGPoint(x: x(b), y: (1 - (v.isFinite ? min(max(v, 0), 4) : 0)) * h)) }
            path.addLine(to: CGPoint(x: w, y: h))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(CGColor(srgbRed: CGFloat(colors[c * 3]), green: CGFloat(colors[c * 3 + 1]), blue: CGFloat(colors[c * 3 + 2]), alpha: 0.85))
            context.fillPath()
        }
        context.setBlendMode(.normal)
        if s.zeroBin > 0 { // black: thin and named, so that it is not taken for a part of the picture
            context.setBlendMode(.normal)
            let at = x(s.zeroBin)
            NSColor(white: 1, alpha: 0.5).setFill()
            CGRect(x: at, y: 0, width: 1, height: h).fill()
            NSAttributedString(string: "0", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.7)]).draw(at: CGPoint(x: at - 8, y: 2))
        }
        context.restoreGState()
        if isStale { return }
        let column = (w - Self.buttonRoom) / 3
        for (i, (name, value)) in [("Min", s.minimum), ("Mean", s.mean), ("Max", s.maximum)].enumerated() {
            let left = CGFloat(i) * column, top = bounds.height - Self.numbers
            NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]).draw(at: CGPoint(x: left, y: top))
            func number(_ size: CGFloat) -> NSAttributedString { NSAttributedString(string: Self.number(value), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor]) }
            let text = number(12)
            (text.size().width > column - 4 ? number(10) : text).draw(at: CGPoint(x: left, y: top + 13))
        }
    }
}
