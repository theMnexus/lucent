import Cocoa

/// Closure instead of target and selector, kept alive by the control it belongs to.
final class ActionTarget: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

private var actionKey: UInt8 = 0
extension NSControl {
    func onAction(_ run: @escaping () -> Void) {
        let target = ActionTarget(run)
        objc_setAssociatedObject(self, &actionKey, target, .OBJC_ASSOCIATION_RETAIN)
        self.target = target
        action = #selector(ActionTarget.fire)
    }
}

enum Controls {
    static func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }
    static func heading(_ text: String, tooltip: String) -> NSTextField {
        let l = label(text, size: 15, weight: .semibold)
        l.toolTip = tooltip
        return l
    }
    static func button(_ title: String, tooltip: String, _ run: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        b.font = .systemFont(ofSize: 12)
        b.toolTip = tooltip.isEmpty ? nil : tooltip
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        b.onAction(run)
        return b
    }
    /// The first of these symbols that this macOS has. A name it does not know gives an empty button without any message, so the tests look at `missing`.
    static func symbol(_ names: String..., label: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage {
        for n in names { if let i = NSImage(systemSymbolName: n, accessibilityDescription: label) { return i.withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? i } }
        missing.insert(names.joined(separator: ", "))
        return NSImage()
    }
    private(set) static var missing: Set<String> = []
    /// A small symbol in front of a name.
    static func mark(_ symbol: String, _ label: String, size: CGFloat = 11) -> NSImageView {
        let v = NSImageView(image: Self.symbol(symbol, label: label, size: size))
        v.contentTintColor = .secondaryLabelColor
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        v.setAccessibilityElement(false) // the name beside it says the same
        return v
    }

    /// A symbol; `label` is what VoiceOver says and the tooltip starts with.
    static func icon(_ symbol: String, _ label: String, toggles: Bool = false, _ run: @escaping () -> Void) -> NSButton {
        let b = button("", tooltip: label, run)
        b.image = Self.symbol(symbol, label: label)
        b.imagePosition = .imageOnly
        b.setAccessibilityLabel(label)
        b.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        if toggles { b.setButtonType(.pushOnPushOff) }
        return b
    }
    /// Symbol and name.
    static func titled(_ symbol: String, _ title: String, _ tooltip: String, _ run: @escaping () -> Void) -> NSButton {
        let b = button(title, tooltip: tooltip, run)
        b.image = Self.symbol(symbol, label: "", size: 11)
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        b.setAccessibilityLabel(title) // not the name of the symbol
        return b
    }
    static func number(_ value: Float, format: String, _ changed: @escaping (Float) -> Void) -> NSTextField {
        let f = NSTextField(string: String(format: format, value))
        f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        f.alignment = .right
        f.controlSize = .small
        f.cell?.sendsActionOnEndEditing = true
        f.onAction { [weak f] in
            guard let f else { return }
            if let v = Float(f.stringValue.replacingOccurrences(of: ",", with: ".")) { changed(v) } else { changed(.nan) }
        }
        return f
    }
    /// Buttons of one width that share the room the other views of the row leave.
    static func row(_ views: [NSView], sharing: [NSView]) -> NSStackView {
        for v in views { v.setContentHuggingPriority(sharing.contains(v) ? .init(200) : .required, for: .horizontal) }
        sharing.forEach { $0.setContentCompressionResistancePriority(.init(200), for: .horizontal) } // they become narrower before the sidebar becomes wider
        let r = row(views, equal: false) // first: views of no common parent cannot be compared
        for v in sharing.dropFirst() { v.widthAnchor.constraint(equalTo: sharing[0].widthAnchor).isActive = true }
        return r
    }
    /// Views side by side with equal widths.
    static func row(_ views: [NSView], equal: Bool = true) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 4
        r.distribution = equal ? .fillEqually : .fill
        return r
    }
    static func column(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let c = NSStackView(views: views)
        c.orientation = .vertical
        c.alignment = .leading
        c.spacing = spacing
        for v in views { v.widthAnchor.constraint(equalTo: c.widthAnchor).isActive = true }
        return c
    }
}

/// An icon without a frame. It lights up under the pointer and takes the accent colour while it is on.
final class QuietButton: NSButton {
    private var isHovered = false { didSet { if oldValue != isHovered { refresh() } } }
    private let toggles: Bool

    init(_ symbol: String, _ label: String, toggles: Bool = false, size: CGFloat = 13, _ run: @escaping () -> Void) {
        self.toggles = toggles
        super.init(frame: .zero)
        image = Controls.symbol(symbol, label: label, size: size, weight: .medium)
        imagePosition = .imageOnly
        title = ""
        isBordered = false
        toolTip = label
        setAccessibilityLabel(label)
        setButtonType(toggles ? .pushOnPushOff : .momentaryChange)
        onAction(run)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        setContentHuggingPriority(.init(760), for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        refresh()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override var state: NSControl.StateValue { didSet { refresh() } }
    override var isEnabled: Bool { didSet { refresh() } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    /// A colour that says something, in place of the usual grey.
    var tint: NSColor? { didSet { refresh() } }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    // No message comes when the button goes away under the pointer, or while a menu it opened has the mouse.
    override func viewDidHide() { super.viewDidHide(); isHovered = false }
    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window) }
        if let new { NotificationCenter.default.addObserver(self, selector: #selector(lostKey), name: NSWindow.didResignKeyNotification, object: new) }
    }
    @objc private func lostKey() { isHovered = false }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        defer { if isHovered, let window { isHovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) } }
        return super.sendAction(action, to: target)
    }
    private func refresh() {
        contentTintColor = tint ?? (toggles && state == .on ? .controlAccentColor : isHovered && isEnabled ? .labelColor : .secondaryLabelColor)
        needsDisplay = true
    }
    private var ground: NSRect { let i = alignmentRectInsets; return NSRect(x: i.left, y: isFlipped ? i.top : i.bottom, width: bounds.width - i.left - i.right, height: bounds.height - i.top - i.bottom) } // what is laid out; the button itself is a little larger
    override var focusRingMaskBounds: NSRect { ground }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: ground, xRadius: 6, yRadius: 6).fill() }
    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = !isEnabled ? 0 : isHighlighted ? 0.2 : isHovered ? 0.1 : 0
        if toggles && state == .on { NSColor.controlAccentColor.withAlphaComponent(0.18 + alpha).setFill() } else { NSColor.labelColor.withAlphaComponent(alpha).setFill() }
        if alpha > 0 || toggles && state == .on { NSBezierPath(roundedRect: ground, xRadius: 6, yRadius: 6).fill() }
        super.draw(dirtyRect)
    }
}

/// Rounded ground that keeps what belongs together together.
final class Card: NSView {
    init(_ content: NSView, inset: NSEdgeInsets = NSEdgeInsets(top: 10, left: 11, bottom: 11, right: 11)) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: topAnchor, constant: inset.top), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset.bottom),
                                     content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset.left), content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset.right)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override func draw(_ dirtyRect: NSRect) { NSColor.quaternarySystemFill.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
}

/// Text that reacts to a click, for titles that open and close what is below them.
final class Click: NSClickGestureRecognizer {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run; super.init(target: nil, action: nil); target = self; action = #selector(fire) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}

/// A colour channel as a round lamp: lit while the channel is shown.
final class ChannelButton: NSButton {
    private let index: Int
    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        title = ""
        setButtonType(.pushOnPushOff)
        isBordered = false
        state = .on
        widthAnchor.constraint(equalToConstant: 14).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5) } // the lamp stands on the edge, the click may miss it a little
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: lamp).fill() }
    private var lamp: NSRect { NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14) }

    override func draw(_ dirtyRect: NSRect) {
        let on = state == .on, color = [NSColor.systemRed, .systemGreen, .systemBlue, .white][index], circle = NSBezierPath(ovalIn: lamp)
        if on, index == 3 { // transparency: the usual checkerboard
            NSGraphicsContext.saveGraphicsState()
            circle.addClip()
            for row in 0..<4 { for column in 0..<4 { (row + column) % 2 == 0 ? NSColor.white.setFill() : NSColor.gray.setFill(); NSRect(x: lamp.minX + CGFloat(column) * 3.5, y: lamp.minY + CGFloat(row) * 3.5, width: 3.5, height: 3.5).fill() } }
            NSGraphicsContext.restoreGraphicsState()
        } else if on { color.setFill(); circle.fill() }
        (on ? NSColor(white: 1, alpha: isHighlighted ? 0.9 : 0.35) : color.withAlphaComponent(isHighlighted ? 0.9 : 0.55)).setStroke()
        circle.lineWidth = on ? 1 : 1.5
        circle.stroke()
        if !on { let slash = NSBezierPath(); slash.move(to: NSPoint(x: lamp.minX + 2.5, y: lamp.minY + 2.5)); slash.line(to: NSPoint(x: lamp.maxX - 2.5, y: lamp.maxY - 2.5)); slash.lineWidth = 1.5; slash.stroke() }
    }
}

/// Small pictures for things the system symbols have no sign for.
enum Pictograms {
    private static func picture(_ label: String, _ draw: @escaping (NSRect) -> Void) -> NSImage {
        let i = NSImage(size: NSSize(width: 20, height: 13), flipped: false) { draw($0); return true }
        i.accessibilityDescription = label
        return i
    }
    /// The colours themselves, from dark to bright.
    static let falseColor = picture("False color") { r in
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSGradient(colors: [NSColor(srgbRed: 0.2, green: 0.1, blue: 0.5, alpha: 1), .systemBlue, .systemTeal, .systemGreen, .systemYellow, .systemOrange, .systemRed])?.draw(in: shape, angle: 0)
    }
    /// The face everyone knows; a folder means Open.
    static var finder: NSImage {
        let i = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        i.size = NSSize(width: 17, height: 17)
        return i
    }
}
