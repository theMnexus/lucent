import Cocoa

/// The measures of every panel. Everything stands on one edge, 16 points from the side; names and values form two columns; groups are further apart than what is in them.
enum Grid {
    static let side: CGFloat = 8 // from the side of the panel to the ground of a row, and from there to its content
    static let row: CGFloat = 26
    static let group: CGFloat = 16
}

/// One line of a panel: sign, name, and what belongs to it.
class PanelRow: NSView {
    /// `names`: width of the column of names; nil lets the name have all the room the content leaves, which then stands on the right.
    init(_ symbol: String?, _ name: String, names: CGFloat?, _ content: NSView, tint: NSColor = .secondaryLabelColor, tooltip: String? = nil) {
        super.init(frame: .zero)
        let label = Controls.label(name), sign = NSImageView()
        if let symbol { sign.image = Controls.symbol(symbol, label: "", size: 12, weight: .medium) }
        sign.contentTintColor = tint
        sign.setAccessibilityElement(false) // the name beside it says the same
        for v in [sign, label, content] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [self, label] as [NSView] { v.toolTip = tooltip }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Grid.row),
            sign.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Grid.side + 8), sign.centerYAnchor.constraint(equalTo: centerYAnchor), sign.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.side + 24), label.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8), content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Grid.side), content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        if let names { label.widthAnchor.constraint(equalToConstant: names).isActive = true } else { content.setContentHuggingPriority(.required, for: .horizontal) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

/// Name, slider and a number that can be typed. A typed value may lie outside the slider's range.
final class SliderRow: PanelRow {
    let field: NSTextField
    let slider: NSSlider
    private let format: String, neutral: String

    /// `neutral`: the value that changes nothing. The track is coloured from there and the number is grey there, so what is changed stands out.
    init(_ name: String, symbol: String, names: CGFloat = 58, unit: String? = nil, neutral: Double, range: ClosedRange<Double>, value: Float, format: String, tooltip: String, _ changed: @escaping (Float) -> Void) {
        self.format = format
        self.neutral = String(format: format, neutral)
        slider = NSSlider(value: Double(value), minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        weak var row: SliderRow?
        field = Controls.number(value, format: format) { v in if v.isFinite { changed(v) } else { row?.revert() } }
        slider.isContinuous = true
        if #available(macOS 26.0, *) { slider.neutralValue = neutral }
        slider.controlSize = .small
        slider.setAccessibilityLabel(name)
        slider.setContentHuggingPriority(.init(200), for: .horizontal)
        slider.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        slider.onAction { [unowned slider] in changed(slider.floatValue) }
        field.setAccessibilityLabel("\(name) value")
        field.widthAnchor.constraint(equalToConstant: 42).isActive = true
        field.isBordered = false // a quiet number; the click makes it a field
        field.drawsBackground = false
        let content = Controls.row([slider, field] + (unit.map { [Controls.label($0, size: 11, color: .secondaryLabelColor)] } ?? []), equal: false)
        for v in [field, slider] as [NSView] { v.toolTip = tooltip }
        super.init(symbol, name, names: names, content, tooltip: tooltip)
        row = self
        show(value)
    }

    private var shown: Float = 0
    func show(_ value: Float) {
        if value != shown { field.abortEditing() } // a number still being edited must not come back later over the newer one
        shown = value
        slider.floatValue = value
        if field.currentEditor() == nil { revert() }
    }
    private func revert() {
        let text = String(format: format, shown)
        field.stringValue = shown == 0 ? text.replacingOccurrences(of: "+", with: "") : text // nothing is neither more nor less
        field.textColor = text == neutral ? .secondaryLabelColor : .labelColor
    }
    var isEnabled: Bool {
        get { slider.isEnabled }
        set { slider.isEnabled = newValue; field.isEnabled = newValue }
    }
}

/// A line that opens a panel: sign, name, how things stand, and an arrow. All of it is the button.
final class LinkRow: PanelRow {
    let button: QuietButton
    private let value = Controls.label("", color: .secondaryLabelColor)

    init(_ symbol: String, _ name: String, names: CGFloat = 58, _ tooltip: String) {
        button = QuietButton(symbol, tooltip) {}
        button.image = nil // the row shows it
        let arrow = NSImageView(image: Controls.symbol("chevron.right", label: "", size: 9, weight: .semibold))
        arrow.contentTintColor = .tertiaryLabelColor
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        value.alignment = .right
        super.init(symbol, name, names: names, Controls.row([value, arrow], equal: false), tooltip: tooltip)
        value.toolTip = tooltip
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button, positioned: .below, relativeTo: subviews.first)
        NSLayoutConstraint.activate([button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor), button.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : button }
    var text: String { get { value.stringValue } set { value.stringValue = newValue; button.setAccessibilityValueDescription(newValue) } }
}

/// Keeps something that is no row on the edge the rows have.
final class Inset: NSView {
    init(_ content: NSView, top: CGFloat = 0, bottom: CGFloat = 0) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: topAnchor, constant: top), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom),
                                     content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.side), content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Grid.side)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

/// What a popover shows. The margins are constraints: a popover squeezes what is in it, and the insets of a stack view give way to that.
class Panel: NSView {
    /// Groups of lines, one below the other.
    func fill(_ groups: [[NSView]], width: CGFloat) {
        let column = Controls.column(groups.flatMap { $0 }, spacing: 2)
        for g in groups.dropLast() { if let last = g.last { column.setCustomSpacing(Grid.group, after: last) } }
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([column.topAnchor.constraint(equalTo: topAnchor, constant: 14), column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14), column.widthAnchor.constraint(equalToConstant: width - 2 * Grid.side),
                                     column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.side), column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Grid.side)])
    }
    static func title(_ text: String, _ explanation: String? = nil, tooltip: String? = nil) -> NSView {
        let lines = [Controls.label(text, size: 13, weight: .semibold)] + (explanation.map { [Controls.label($0, size: 11, color: .secondaryLabelColor)] } ?? [])
        lines.forEach { $0.toolTip = tooltip }
        return Inset(Controls.column(lines, spacing: 2), bottom: 4)
    }

    // Has the keys when it opens, so that no number is selected before anybody clicked one.
    weak var popover: NSPopover?
    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { popover?.close() } else { super.keyDown(with: event) } }
}
