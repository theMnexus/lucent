import Cocoa

/// Shortcuts, network state and credits.
final class HelpWindow: NSObject, NSWindowDelegate {
    private let session: LCSession
    private var panel: NSPanel?
    private let network = NSTextField(wrappingLabelWithString: "")
    private var timer: Timer?

    init(session: LCSession) { self.session = session }

    static let sections: [(String, [(String, String)])] = [
        ("Image loading", [("Cmd+O", "Open images"), ("Cmd+Shift+O", "Open a folder: all images in it and in its subfolders"), ("Cmd+S", "Save view as image"), ("Cmd+R or F5", "Reload image"), ("Cmd+Shift+R or Cmd+F5", "Reload all images"), ("Cmd+W", "Close image"), ("Cmd+Shift+W", "Close all images"),
                           ("Cmd+C", "Copy image to clipboard"), ("Cmd+Shift+C", "Copy image's path to clipboard"), ("Cmd+V", "Paste image from clipboard"), ("Edit menu", "Open copied pictures automatically"), ("Cmd+Shift+T", "Copy the text in the picture"), ("Cmd+Opt+C", "Copy the color under the pointer")]),
        ("Drawing", [("Cmd+Shift+A", "Start or stop drawing"), ("A, L, R, E", "Arrow, line, rectangle, ellipse"), ("D, M", "Pen, highlighter"), ("T, C", "Text, counting numbers"), ("P", "Cover with a black box"), ("V", "Move and change"), ("Shift while drawing", "Square, or steps of 45 degrees"), ("Delete, Cmd+Z", "Remove, undo"), ("Escape", "Deselect, then stop drawing")]),
        ("Image options", [("Left click", "Select hovered image"), ("1...9", "Select N-th image"), ("Down/Up or S/W or Ctrl+Tab/Ctrl+Shift+Tab", "Select next/previous image"), ("Home/End", "Select first/last image"),
                           ("M", "Group similar images (brackets, same scene)"), ("T", "Show only the current image's group"), ("Z or click a group's colored strip", "Collapse/expand that group"),
                           ("Shift+Z", "Collapse/expand all groups"), ("Opt+Down/Up", "Select next/previous group"), ("Click and drag or H/J/K/L (+Shift/Ctrl)", "Translate image"), ("Click and drag + C (hold)", "Crop image; a click removes the crop"),
                           ("+/- or scroll or pinch (+Shift/Ctrl)", "Zoom in/out of image"), ("Cmd+0", "Zoom to actual size"), ("Cmd+9/F", "Zoom to fit"), ("N", "Auto: stretch from black to white"), ("R", "Reset light, colors and zoom"),
                           ("U", "Toggle clipping to [0, 1] (LDR mode)"), ("Shift+Right/Left or Shift+D/A", "Select next/previous tonemap"), ("E/Shift+E", "Increase/decrease exposure by 0.5"), ("O/Shift+O", "Increase/decrease offset by 0.1"),
                           ("G/Shift+G", "Increase/decrease gamma by 0.1"), ("B (hold)", "Draw a border around the image"), ("Cmd+'", "Grid for level and upright lines"), ("Shift+Ctrl (hold)", "Display sRGB bytes when zoomed in"), ("Enter", "Rename the image")]),
        ("Reference options", [("V or Cmd+D", "Before/after slider: reference left, selected image right"), ("Shift (hold)", "View currently selected reference"), ("Right click or Shift+left click", "Select hovered image as reference"), ("Shift+1...9", "Select N-th image as reference"),
                               ("Shift+Down/Up or Shift+S/W", "Select next/previous image as reference"), ("Ctrl (hold)", "View selected image if reference is selected"), ("Ctrl+Right/Left or Ctrl+D/A", "Select next/previous error metric")]),
        ("Channel group options", [("Left click", "Select hovered channel group"), ("Ctrl+1...9", "Select N-th channel group"), ("Right/Left or D/A or ]/[", "Select next/previous channel group"), ("X", "Ungroup current channel group")]),
        ("Interface", [("Opt+Enter", "Maximize"), ("Cmd+B", "Toggle sidebar"), ("?", "Show help (this window)"), ("I", "Show image info and metadata"), ("Cmd+F", "Find image or channel group"), ("Escape", "Reset find string"), ("Cmd+Q", "Quit")]),
    ]
    private static let libraries = "args, bcdec, cfitsio, clip, concurrentqueue, dav1d, DirectXTex, DirectXMath, DirectX-Headers, etcdec, GDCM, Imath, jxrlib, KTX-Software, libdeflate, libexif, libexpat, libheif, libjpeg-turbo, libjxl, libpng, Little-CMS, libtiff, LibRaw, librtprocess, libwebp, NanoGUI (math types), OpenEXR, OpenJPEG, qoi, small_vector, stb_image, tinylogger, UTF8-CPP, XMP-Toolkit-SDK, xsimd, zlib"

    func toggle() {
        if let panel, panel.isVisible { panel.close(); return }
        let p = panel ?? make()
        panel = p
        p.center()
        p.makeKeyAndOrderFront(nil)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func windowWillClose(_ notification: Notification) { timer?.invalidate(); timer = nil }
    private func refresh() { network.stringValue = session.networkStatus.map { $0.joined(separator: ":  ") }.joined(separator: "\n") }

    static func shortcuts() -> NSAttributedString {
        let out = NSMutableAttributedString(), column = NSMutableParagraphStyle()
        column.tabStops = [NSTextTab(textAlignment: .left, location: 270)]
        column.headIndent = 270
        column.paragraphSpacing = 3
        for (title, rows) in sections {
            out.append(NSAttributedString(string: (out.length == 0 ? "" : "\n") + title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            for (keys, what) in rows {
                out.append(NSAttributedString(string: what + "\t", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: column]))
                out.append(NSAttributedString(string: keys + "\n", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: column]))
            }
        }
        return out
    }

    func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 620), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        p.title = "Lucent 2 help"
        p.appearance = NSAppearance(named: .darkAqua)
        p.isReleasedWhenClosed = false
        p.delegate = self
        let tabs = NSTabView(frame: p.contentView!.bounds.insetBy(dx: 10, dy: 10))
        tabs.autoresizingMask = [.width, .height]
        func add(_ title: String, _ content: NSAttributedString? = nil, view: NSView? = nil) {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            if let content {
                let scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
                text.isEditable = false
                text.drawsBackground = false
                scroll.drawsBackground = false
                text.textContainerInset = NSSize(width: 10, height: 10)
                text.textStorage?.setAttributedString(content)
                item.view = scroll
            } else if let view {
                let holder = NSView()
                view.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(view)
                NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: holder.topAnchor, constant: 16), view.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16), view.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16)])
                item.view = holder
            }
            tabs.addTabViewItem(item)
        }
        add("Keybindings", Self.shortcuts())
        add("Network", view: network)
        let about = NSMutableAttributedString(string: "Lucent 2\n", attributes: [.font: NSFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: NSColor.labelColor])
        about.append(NSAttributedString(string: "Version \(session.versionText)\n\nLucent is a fork of tev by Thomas Müller (tom94.net), released under the GNU General Public License, version 3.\nSource of tev: https://github.com/Tom94/tev\nSource of Lucent: https://github.com/theMnexus/lucent\n\nIt was built directly or indirectly upon these libraries:\n\(Self.libraries)",
                                        attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        add("About", about)
        p.contentView!.addSubview(tabs)
        return p
    }
}
