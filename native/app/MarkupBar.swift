import Cocoa

/// The strip above the picture while drawing: tools, colours, thickness, history. In a narrow window the less important parts go first.
final class MarkupBar: NSView {
    static let height: CGFloat = 40
    private unowned let markup: MarkupController
    private var tools: NSSegmentedControl!, sizes: NSSegmentedControl!, undo: NSButton!, redo: NSButton!, remove: NSButton!
    private var swatches: [NSButton] = []
    private let well = NSColorWell(style: .minimal)

    init(markup: MarkupController, copy: @escaping () -> Void, save: @escaping () -> Void) {
        self.markup = markup
        super.init(frame: .zero)
        func symbol(_ name: String, _ label: String, _ points: CGFloat = 13) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: points, weight: .medium)) ?? NSImage() }
        func segments(_ images: [NSImage], _ tips: [String], _ label: String, width: CGFloat, _ run: @escaping (Int) -> Void) -> NSSegmentedControl {
            let c = NSSegmentedControl(images: images, trackingMode: .selectOne, target: nil, action: nil)
            for (i, t) in tips.enumerated() { c.setToolTip(t, forSegment: i); c.setWidth(width, forSegment: i) }
            c.setAccessibilityLabel(label)
            c.onAction { [unowned c] in run(c.selectedSegment) }
            return c
        }
        tools = segments(MarkupController.tools.map { symbol($0.symbol, $0.name) }, MarkupController.tools.map(\.name), "Drawing tools", width: 30) { markup.choose(tool: MarkupController.tools[$0].tool) }
        sizes = segments([4, 8, 12].map { symbol("circle.fill", "Thickness", $0) }, ["Thin", "Medium", "Thick"], "Thickness", width: 26) { markup.choose(size: $0) }
        swatches = MarkupController.colors.map { color, name in
            let b = Controls.icon("circle.fill", name) { markup.choose(color: color) }
            b.isBordered = false
            b.widthAnchor.constraint(equalToConstant: 20).isActive = true
            return b
        }
        well.setAccessibilityLabel("Another color")
        well.toolTip = "Another color"
        well.onAction { [unowned well] in markup.choose(color: well.color) }
        well.widthAnchor.constraint(equalToConstant: 38).isActive = true
        undo = Controls.icon("arrow.uturn.backward", "Undo (Cmd+Z)") { markup.undo() }
        redo = Controls.icon("arrow.uturn.forward", "Redo (Cmd+Shift+Z)") { markup.redo() }
        remove = Controls.icon("trash", "Remove the selected drawing (Delete)") { markup.removeSelected() }
        let copyButton = Controls.icon("doc.on.doc", "Copy the picture with the drawings (Cmd+C)", copy), saveButton = Controls.icon("square.and.arrow.down", "Save as a new file (Cmd+S)", save)
        let done = Controls.icon("checkmark", "Done: close the drawing bar, the drawings stay (Esc)") { markup.isActive = false }

        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        bar.detachesHiddenViews = true
        let colors = NSStackView(views: swatches)
        colors.spacing = 2
        for (v, priority) in [(tools!, 1000), (colors, 700), (well, 300), (sizes!, 600), (undo!, 500), (redo!, 450), (remove!, 400)] as [(NSView, Float)] { bar.addView(v, in: .leading); bar.setVisibilityPriority(.init(priority), for: v) }
        for (v, priority) in [(copyButton, 350), (saveButton, 340), (done, 900)] as [(NSView, Float)] { bar.addView(v, in: .trailing); bar.setVisibilityPriority(.init(priority), for: v) }
        bar.setClippingResistancePriority(.init(1), for: .horizontal)
        bar.setHuggingPriority(.init(1), for: .horizontal)
        let line = NSBox()
        line.boxType = .separator
        for v in [bar, line] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor), bar.topAnchor.constraint(equalTo: topAnchor), bar.bottomAnchor.constraint(equalTo: bottomAnchor),
                                     line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor), line.bottomAnchor.constraint(equalTo: bottomAnchor)])
        update()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func update() {
        tools.selectedSegment = MarkupController.tools.firstIndex { $0.tool == markup.tool } ?? -1
        sizes.selectedSegment = markup.size
        for (b, (color, name)) in zip(swatches, MarkupController.colors) {
            let chosen = color == markup.color
            b.image = NSImage(systemSymbolName: chosen ? "checkmark.circle.fill" : "circle.fill", accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(paletteColors: chosen ? [name == "White" || name == "Yellow" ? .black : .white, color] : [color])))
            b.setAccessibilityValue(chosen ? "selected" : "")
        }
        if !well.isActive { well.color = markup.color }
        undo.isEnabled = markup.current?.canUndo == true
        redo.isEnabled = markup.current?.canRedo == true
        remove.isEnabled = markup.selected != nil
    }
}
