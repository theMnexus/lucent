import Cocoa

enum MainMenu {
    static func make() -> NSMenu {
        typealias W = MainWindowController
        let main = NSMenu()
        @discardableResult func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title), holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            items.forEach(m.addItem)
            holder.submenu = m
            main.addItem(holder)
            return m
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = flags
            return i
        }
        func submenu(_ title: String, _ m: NSMenu) -> NSMenuItem { let i = item(title, nil); i.submenu = m; return i }
        let line = { NSMenuItem.separator() }

        let services = NSMenu(title: "Services"), recent = NSMenu(title: "Open Recent")
        NSApp.servicesMenu = services
        recent.delegate = RecentFiles.shared
        menu("Lucent 2", [item("About Lucent 2", #selector(AppDelegate.showAbout(_:))), line(), submenu("Services", services), line(), item("Hide Lucent 2", #selector(NSApplication.hide(_:)), "h"),
                          item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(),
                          item("Quit Lucent 2", #selector(NSApplication.terminate(_:)), "q")])
        menu("File", [item("Open...", #selector(W.openImages(_:)), "o"), item("Open Folder...", #selector(W.openFolder(_:)), "o", [.command, .shift]), submenu("Open Recent", recent), line(), item("Close Image", #selector(W.closeImage(_:)), "w"), item("Close All Images", #selector(W.closeAllImages(_:)), "w", [.command, .shift]),
                      item("Save View As...", #selector(W.saveImage(_:)), "s"), line(), item("Reload", #selector(W.reloadImage(_:)), "r"), item("Reload All", #selector(W.reloadAllImages(_:)), "r", [.command, .shift]), line(),
                      item("Show in Finder", #selector(W.revealInFinder(_:)), "r", [.command, .option])])
        menu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), line(), item("Cut", #selector(NSText.cut(_:)), "x"),
                      item("Copy", #selector(W.copy(_:)), "c"), item("Copy Path", #selector(W.copyPath(_:)), "c", [.command, .shift]), item("Paste", #selector(W.paste(_:)), "v"),
                      item("Open Copied Pictures Automatically", #selector(W.toggleClipboardWatch(_:))),
                      item("Select All", #selector(NSText.selectAll(_:)), "a"), line(), item("Copy Text in Picture", #selector(W.copyText(_:)), "t", [.command, .shift]), item("Copy Color Under Pointer", #selector(W.copyColor(_:)), "c", [.command, .option]), line(),
                      item("Draw on Picture", #selector(W.toggleMarkup(_:)), "a", [.command, .shift]), item("Remove All Drawings", #selector(W.removeDrawings(_:))), line(), item("Rename in List", #selector(W.renameImage(_:))), item("Find", #selector(W.findImage(_:)), "f")])
        menu("View", [item("Actual Size", #selector(W.actualSize(_:)), "0"), item("Zoom to Fit", #selector(W.fitImage(_:)), "9"), item("Zoom In", #selector(W.zoomIn(_:)), "+"), item("Zoom Out", #selector(W.zoomOut(_:)), "-"),
                      item("Two Fingers Move the Picture", #selector(W.toggleScrollMoves(_:))), line(),
                      item("First Image", #selector(W.firstImage(_:))), item("Last Image", #selector(W.lastImage(_:))), line(),
                      item("Before/After Slider", #selector(W.toggleSplit(_:)), "d"), item("Grid", #selector(W.toggleGrid(_:)), "'"), line(),
                      item("Normalize Exposure", #selector(W.normalizeView(_:))), item("Reset View", #selector(W.resetView(_:))), item("Group Similar Images", #selector(W.groupImages(_:))), line(),
                      item("Hide Sidebar", #selector(W.toggleSidebar(_:)), "b"), item("Show Image Info", #selector(W.toggleInfo(_:)), "i"), item("Hide Status Bar", #selector(W.toggleStatusBar(_:)), "/"),
                      item("Customize Toolbar...", #selector(NSWindow.runToolbarCustomizationPalette(_:))), line(), item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        NSApp.windowsMenu = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), line(), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))])
        NSApp.helpMenu = menu("Help", [item("Lucent Help", #selector(W.toggleHelp(_:)), "?", .command)])
        return main
    }
}

/// File, Open Recent. The same list as in the Dock menu.
final class RecentFiles: NSObject, NSMenuDelegate {
    static let shared = RecentFiles()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = Preferences.isActive ? NSDocumentController.shared.recentDocumentURLs : []
        for url in urls {
            let i = NSMenuItem(title: url.lastPathComponent, action: #selector(MainWindowController.openRecent(_:)), keyEquivalent: "")
            i.representedObject = url
            i.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            i.image = icon
            menu.addItem(i)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: urls.isEmpty ? nil : #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        clear.target = NSDocumentController.shared
        menu.addItem(clear)
    }
}
