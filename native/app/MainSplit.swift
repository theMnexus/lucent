import Cocoa

/// The system's own sidebar, content and inspector, so materials, title bar, dragging, collapsing and full screen behave as everywhere on macOS.
final class MainSplit: NSSplitViewController {
    let sidebar: NSSplitViewItem, picture: NSSplitViewItem, info: NSSplitViewItem

    init(sidebar: NSView, picture: NSView, info: NSView) {
        self.sidebar = NSSplitViewItem(sidebarWithViewController: Holder(sidebar))
        self.picture = NSSplitViewItem(viewController: Holder(picture))
        self.info = NSSplitViewItem(inspectorWithViewController: Holder(info))
        super.init(nibName: nil, bundle: nil)
        self.sidebar.minimumThickness = SidebarView.minimumWidth
        self.sidebar.maximumThickness = 480
        self.picture.minimumThickness = 240
        self.info.minimumThickness = 280
        self.info.maximumThickness = 520
        self.info.canCollapse = true
        self.info.isCollapsed = true
        [self.sidebar, self.picture, self.info].forEach(addSplitViewItem)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Animated on screen, at once otherwise.
    func setCollapsed(_ item: NSSplitViewItem, _ collapsed: Bool) {
        if view.window?.isVisible == true { item.animator().isCollapsed = collapsed } else { item.isCollapsed = collapsed }
    }

    /// Keeps its view clear of the title bar and toolbar.
    private final class Holder: NSViewController {
        private let content: NSView
        init(_ content: NSView) { self.content = content; super.init(nibName: nil, bundle: nil) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
        override func loadView() {
            view = NSView()
            content.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(content)
            let safe = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: safe.topAnchor), content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                                         content.leadingAnchor.constraint(equalTo: safe.leadingAnchor), content.trailingAnchor.constraint(equalTo: safe.trailingAnchor)])
        }
    }
}
