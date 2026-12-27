import Cocoa

/// Line under the picture: the pixel under the pointer on the left, channel group, zoom and size on the right.
final class StatusBar: NSView {
    static let height: CGFloat = 24
    let pixel = Controls.label("", size: 11, color: .secondaryLabelColor), facts = Controls.label("", size: 11, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        let line = NSBox()
        line.boxType = .separator
        for l in [pixel, facts] { l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); l.isSelectable = false }
        facts.alignment = .right
        facts.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        for v in [line, pixel, facts] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let gap = pixel.trailingAnchor.constraint(lessThanOrEqualTo: facts.leadingAnchor, constant: -12)
        gap.priority = .init(999) // the bar has no width yet when the window is made
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            pixel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), pixel.centerYAnchor.constraint(equalTo: centerYAnchor), gap,
            facts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), facts.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

/// Drawing bar, picture, channel groups and status bar, one above the other.
final class PictureView: NSView {
    let canvas: CanvasView, channels: ChannelGroupBar, status = StatusBar(), notice = Notice()
    var tools: MarkupBar? { didSet { oldValue?.removeFromSuperview(); if let tools { addSubview(tools) }; needsLayout = true } }

    init(canvas: CanvasView, channels: ChannelGroupBar) {
        self.canvas = canvas
        self.channels = channels
        super.init(frame: .zero)
        channels.isHidden = true
        for v in [canvas, channels, status, notice] as [NSView] { addSubview(v) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let statusHeight = status.isHidden ? 0 : StatusBar.height, channelHeight = channels.isHidden ? 0 : ChannelGroupBar.height
        let top = tools.map { $0.isHidden ? 0 : MarkupBar.height } ?? 0
        tools?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: MarkupBar.height)
        let height = max(1, bounds.height - statusHeight - channelHeight - top)
        canvas.frame = NSRect(x: 0, y: top, width: max(1, bounds.width), height: height)
        notice.place(in: canvas.frame)
        channels.frame = NSRect(x: 8, y: top + height + 3, width: max(1, bounds.width - 16), height: max(1, channelHeight - 6))
        status.frame = NSRect(x: 0, y: bounds.height - statusHeight, width: bounds.width, height: max(1, statusHeight))
    }
}
