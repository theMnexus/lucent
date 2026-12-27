import Cocoa

/// A short line over the picture that says what just happened, and goes away by itself.
final class Notice: NSView {
    private let label = Controls.label("", size: 13, weight: .medium, color: .white)
    private var turn = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.85).cgColor
        layer?.cornerRadius = 8
        isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        let end = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        end.priority = .init(999) // no width before its first use
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), end, label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var text: String { isHidden ? "" : label.stringValue }
    func show(_ text: String, for seconds: Double = 2.5) {
        label.stringValue = text
        isHidden = false
        superview?.needsLayout = true
        turn += 1
        let mine = turn
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if let self, turn == mine { isHidden = true } }
    }
    /// Centred near the lower edge of `area`.
    func place(in area: NSRect) {
        let width = min(label.intrinsicContentSize.width + 30, area.width - 20)
        frame = NSRect(x: (area.midX - width / 2).rounded(), y: area.maxY - 52, width: max(width, 1), height: 34)
    }
}
