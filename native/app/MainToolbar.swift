import Cocoa
import UniformTypeIdentifiers

extension NSToolbarItem.Identifier {
    static let openImages = Self("open"), saveImage = Self("save"), zoomPicture = Self("zoom"), shareImage = Self("share"), previousNext = Self("previousNext"), drawOnPicture = Self("draw"), compareImages = Self("compare")
}

final class MainToolbar: NSObject, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate {
    private unowned let controller: MainWindowController
    let toolbar = NSToolbar(identifier: "Lucent2")

    init(controller: MainWindowController) {
        self.controller = controller
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = Preferences.isActive
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .previousNext, .flexibleSpace, .openImages, .saveImage, .zoomPicture, .compareImages, .drawOnPicture, .shareImage, .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + [.space] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func image(_ name: String, _ label: String) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage() }
        func button(_ symbol: String, _ label: String, _ tip: String, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = image(symbol, label)
            item.label = label
            item.toolTip = tip
            item.target = controller
            item.action = action
            item.isBordered = true
            return item
        }
        switch id {
        case .openImages: return button("folder", "Open", "Open images or a folder (Cmd+O)", #selector(MainWindowController.openImages(_:)))
        case .saveImage: return button("square.and.arrow.down", "Save", "Save the picture as shown, as a new file (Cmd+S)", #selector(MainWindowController.saveImage(_:)))
        case .drawOnPicture: return button("pencil.tip.crop.circle", "Draw", "Draw on the picture: arrows, text, boxes (Cmd+Shift+A)", #selector(MainWindowController.toggleMarkup(_:)))
        case .compareImages: return button("square.split.2x1", "Before/After", "Slide between the reference and the selected picture (V)", #selector(MainWindowController.toggleSplit(_:)))
        case .previousNext:
            let labels = ["First image", "Previous image", "Next image", "Last image"]
            let group = NSToolbarItemGroup(itemIdentifier: id, images: zip(["arrow.up.to.line", "chevron.up", "chevron.down", "arrow.down.to.line"], labels).map(image), selectionMode: .momentary, labels: labels, target: controller, action: #selector(MainWindowController.stepFromToolbar(_:)))
            group.label = "Previous/Next"
            group.toolTip = "First, previous, next, last image (Home, Up, Down, End)"
            group.controlRepresentation = .expanded // four signs: left to itself macOS makes an empty menu of them
            group.isNavigational = true
            return group
        case .zoomPicture:
            let labels = ["Zoom out", "Zoom to fit", "Actual size", "Zoom in"]
            let symbols = ["minus.magnifyingglass", "arrow.up.left.and.down.right.magnifyingglass", "1.magnifyingglass", "plus.magnifyingglass"]
            let group = NSToolbarItemGroup(itemIdentifier: id, images: zip(symbols, labels).map(image), selectionMode: .momentary, labels: labels, target: controller, action: #selector(MainWindowController.zoomFromToolbar(_:)))
            group.label = "Zoom"
            group.controlRepresentation = .expanded // collapsed it is a menu without a name
            group.toolTip = "Zoom out, fit (F), actual size (Cmd+0), zoom in"
            return group
        case .shareImage:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.delegate = self
            item.label = "Share"
            item.toolTip = "Share the image file"
            return item
        default: return nil
        }
    }

    /// The file itself; with drawings on it, the picture as shown.
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        guard controller.canvas.markup.hasContent else { return controller.currentFile.map { [$0] } ?? [] }
        // macOS asks for the items also to see whether the button is on: nothing may be drawn yet. Another picture may be on screen by the time the
        // other app takes it, and that one must not be sent under this name.
        let shared = controller.session.currentImage, version = shared?.version
        let provider = NSItemProvider()
        provider.suggestedName = ((controller.session.currentImage?.path ?? "Picture") as NSString).lastPathComponent
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { [weak controller, weak shared] done in
            DispatchQueue.main.async {
                guard let controller, let shared, controller.session.currentImage === shared, shared.version == version else { done(nil, CocoaError(.userCancelled)); return }
                controller.composePicture { image, _ in
                    DispatchQueue.global(qos: .userInitiated).async { done(image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }, image == nil ? CocoaError(.fileReadUnknown) : nil) }
                }
            }
            return nil
        }
        return [provider]
    }
}
