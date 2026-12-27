import Cocoa

/// What the app remembers between launches. Off without a bundle identifier, so test programs neither read nor write anything.
enum Preferences {
    static let isActive = Bundle.main.bundleIdentifier != nil
    static var store: UserDefaults? = isActive ? .standard : nil // tests put a store of their own here
    private static func flag(_ key: String, _ standard: Bool) -> Bool { store?.object(forKey: key) as? Bool ?? standard }
    private static func set(_ key: String, _ value: Bool) { store?.set(value, forKey: key) }
    private static func number(_ key: String) -> Int? { store?.object(forKey: key) as? Int }

    static var alwaysFits: Bool { get { flag("AlwaysFit", false) } set { set("AlwaysFit", newValue) } }
    static var growsWindow: Bool { get { flag("GrowWindow", false) } set { set("GrowWindow", newValue) } }
    static var hidesStatusBar: Bool { get { flag("HideStatusBar", false) } set { set("HideStatusBar", newValue) } }
    static var scrollMoves: Bool { get { flag("ScrollMoves", false) } set { set("ScrollMoves", newValue) } }

    static var watchesClipboard: Bool { get { flag("WatchClipboard", false) } set { set("WatchClipboard", newValue) } }
    static var opensSubfolders: Bool { get { flag("OpenSubfolders", true) } set { set("OpenSubfolders", newValue) } }
    static var smallRows: Bool { get { flag("SmallRows", false) } set { set("SmallRows", newValue) } }
    static var showsLight: Bool { get { flag("ShowLight", false) } set { set("ShowLight", newValue) } }
    static var showsAllMetadata: Bool { get { flag("ShowAllMetadata", false) } set { set("ShowAllMetadata", newValue) } }
    static var showsGrid: Bool { get { flag("ShowGrid", false) } set { set("ShowGrid", newValue) } }
    static var markTool: Int? { get { number("MarkTool") } set { store?.set(newValue, forKey: "MarkTool") } } // -1: move and change
    static var markColor: Int { get { number("MarkColor") ?? 0 } set { store?.set(newValue, forKey: "MarkColor") } }
    static var markSize: Int { get { number("MarkSize") ?? 1 } set { store?.set(newValue, forKey: "MarkSize") } }

    static func noteOpened(_ urls: [URL]) { if isActive { urls.prefix(10).reversed().forEach(NSDocumentController.shared.noteNewRecentDocumentURL) } }
}
