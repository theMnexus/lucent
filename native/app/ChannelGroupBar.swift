import Cocoa

/// Channel groups of the current image, along the bottom of the window. Only there when it has more than one.
final class ChannelGroupBar: NSScrollView {
    static let height: CGFloat = 32
    private let session: LCSession
    private let control = NSSegmentedControl()
    private var names: [String] = []

    init(session: LCSession) {
        self.session = session
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .allowed
        control.trackingMode = .selectOne
        control.controlSize = .regular
        control.setAccessibilityLabel("Channel groups")
        control.toolTip = "Channel groups. Shortcuts: Right/Left or ]/[, Ctrl+1 to 9"
        control.onAction { [unowned self] in if names.indices.contains(control.selectedSegment) { session.selectChannelGroup(names[control.selectedSegment]) } }
        documentView = control
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func update() {
        let groups = session.visibleChannelGroups
        if groups != names {
            names = groups
            control.segmentCount = groups.count
            for (i, g) in groups.enumerated() { control.setLabel(g, forSegment: i); control.setWidth(0, forSegment: i) }
            control.sizeToFit()
            control.setFrameOrigin(NSPoint(x: 0, y: 0))
        }
        guard let i = names.firstIndex(of: session.currentChannelGroup) else { control.selectedSegment = -1; return }
        control.selectedSegment = i
        // Keep the selected group in view; segments have no public frame, so estimate from the share of the width.
        let share = control.frame.width / CGFloat(max(1, names.count))
        control.scrollToVisible(NSRect(x: CGFloat(i) * share, y: 0, width: share, height: 1))
    }
}
