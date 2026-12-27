import Cocoa

/// All keyboard commands, by physical key, so the keyboard layout and Vietnamese input methods do not matter. Port of ImageViewer::keyboard_event.
final class KeyCommands {
    private unowned let c: MainWindowController
    init(controller: MainWindowController) { c = controller }

    enum Key: UInt16, CaseIterable {
        case a = 0, s, d, f, h, g, z, x, c, v, b = 11, q, w, e, r, y, t
        case one = 18, two, three, four, six, five, equal, nine, seven, minus, eight, zero, rightBracket, o, u, leftBracket, i, p
        case enter = 36, l, j, k = 40, semicolon, comma = 43, slash, n, m, period
        case tab = 48, space, escape = 53
        case padPlus = 69, padEnter = 76, padMinus = 78, padEqual = 81
        case f5 = 96, f12 = 111, home = 115, pageUp, end = 119, pageDown = 121, left = 123, right, down, up
    }
    static let digits: [Key] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .zero]

    func up(_ event: NSEvent) {
        if event.keyCode == Key.c.rawValue { c.canvas.setCropKey(false) }
        if event.keyCode == Key.b.rawValue { c.canvas.setBorderKey(false) }
    }

    /// Returns false when the key means nothing here.
    @discardableResult func down(_ event: NSEvent) -> Bool {
        guard let key = Key(rawValue: event.keyCode) else { return false }
        let f = event.modifierFlags
        return down(key, command: f.contains(.command), shift: f.contains(.shift), control: f.contains(.control), option: f.contains(.option), isRepeat: event.isARepeat)
    }

    func down(_ key: Key, command: Bool, shift: Bool, control: Bool, option: Bool, isRepeat: Bool) -> Bool {
        if command { return !control && !option && commandKey(key, shift: shift) } // Cmd+Ctrl and Cmd+Opt belong to the menu and to macOS
        if repeating(key, shift: shift, control: control, option: option, isRepeat: isRepeat) { return true }
        if isRepeat { return Self.single.contains(key) } // swallow it, or macOS beeps
        return once(key, shift: shift, control: control, option: option)
    }

    private static let single: Set<Key> = Set(digits + [.home, .end, .enter, .padEnter, .n, .u, .i, .r, .x, .f, .slash, .f5, .f12, .space, .escape, .m, .z, .t, .b, .c, .tab, .v])

    // Also in the menu, which gets them first. F5 and the digits are only here.
    private func commandKey(_ key: Key, shift: Bool) -> Bool {
        switch key {
        case .zero: c.actualSize(nil)
        case .equal, .padPlus: c.zoomIn(nil)
        case .minus, .padMinus: c.zoomOut(nil)
        case .f: c.findImage(nil)
        case .nine: c.fitImage(nil)
        case .r: shift ? c.reloadAllImages(nil) : c.reloadImage(nil)
        case .f5: c.reloadAllImages(nil)
        case .b: c.toggleSidebar(nil)
        case .o: c.openImages(nil)
        case .s: c.saveImage(nil)
        case .c: shift ? c.copyPath(nil) : c.copy(nil)
        case .v: c.paste(nil)
        case .w: shift ? c.closeAllImages(nil) : c.closeImage(nil)
        default:
            guard Self.digits.contains(key) else { return false } // Cmd+1 to 8 select images like the plain digits
            return once(key, shift: shift, control: false, option: false)
        }
        return true
    }

    private func once(_ key: Key, shift: Bool, control: Bool, option: Bool) -> Bool {
        let s = c.session
        func pick(_ image: LCImage?) { if shift { image.map(c.sidebar.list.toggleReference) } else { s.select(image) } }
        if let n = Self.digits.firstIndex(of: key) {
            if control && !shift {
                let groups = s.visibleChannelGroups
                if n < groups.count { s.selectChannelGroup(groups[n]) }
            } else {
                pick(s.visibleImage(at: n))
            }
            return true
        }
        switch key {
        case .home: pick(s.visibleImage(at: 0))
        case .end: pick(s.visibleImage(at: .max))
        case .enter, .padEnter: option ? c.toggleMaximized(nil) : c.renameImage(nil)
        case .f: c.fitImage(nil)
        case .n: s.normalizeExposureAndOffset()
        case .u: s.clipToLdr.toggle()
        case .i: c.toggleInfo(nil)
        case .r: c.resetView(nil)
        case .x: s.ungroupCurrentChannelGroup()
        case .slash where shift: c.toggleHelp(nil)
        case .f5: c.reloadImage(nil)
        case .f12: break // opened a console on Windows only
        case .space: break // nothing; without this line macOS beeps
        case .escape: c.sidebar.clearFilter()
        case .m: s.groupSimilarImages()
        case .z: if shift { s.allGroupsCollapsed.toggle() } else if let i = s.pendingImage ?? s.currentImage { s.toggleGroupCollapsed(i.similarityGroup) }
        case .t: s.groupFilterEnabled.toggle()
        case .c: c.canvas.setCropKey(true)
        case .b: c.canvas.setBorderKey(true)
        case .v: c.toggleSplit(nil)
        default: return false
        }
        return true
    }

    private func repeating(_ key: Key, shift: Bool, control: Bool, option: Bool, isRepeat: Bool) -> Bool {
        let s = c.session, canvas = c.canvas
        let steps: Set<Key> = [.up, .down, .left, .right, .w, .s, .a, .d, .pageUp, .pageDown, .leftBracket, .rightBracket] // and Ctrl+Tab
        if isRepeat, steps.contains(key) || key == .tab && control, s.pendingImage != nil || s.pendingReference != nil { return true } // wait for the image instead of running ahead of it

        func step(_ forward: Bool) {
            if shift && key != .tab { s.selectNextReference(forward) } else { s.selectNext(forward) }
        }
        func sideways(_ forward: Bool) {
            func turned<T: RawRepresentable>(_ v: T, _ count: Int) -> T where T.RawValue == Int { T(rawValue: (v.rawValue + (forward ? 1 : count - 1)) % count)! }
            if shift { s.tonemap = turned(s.tonemap, LCTonemap.count.rawValue) } else if control { if s.referenceImage != nil { s.metric = turned(s.metric, LCMetric.count.rawValue) } } else { s.selectNextChannelGroup(forward) }
        }
        let zoom: CGFloat = shift ? 1 / 8 : control ? 8 : 1
        let distance: CGFloat = shift ? (control ? 1 : 8) : control ? 512 : 64
        switch key {
        case .padPlus, .equal, .padEqual: canvas.zoom(steps: zoom)
        case .padMinus, .minus: canvas.zoom(steps: -zoom)
        case .e: s.exposure += shift ? -0.5 : 0.5
        case .o: s.offset += shift ? -0.1 : 0.1
        case .g: if s.tonemap == .gamma { s.gamma += shift ? -0.1 : 0.1 }
        case .up where option: s.selectNeighborGroup(false)
        case .down where option: s.selectNeighborGroup(true)
        case .up, .w, .pageUp: step(false)
        case .down, .s, .pageDown: step(true)
        case .tab where control: s.selectNext(!shift)
        case .right, .d, .rightBracket: sideways(true)
        case .left, .a, .leftBracket: sideways(false)
        case .h: canvas.pan(dx: distance, dy: 0)
        case .l: canvas.pan(dx: -distance, dy: 0)
        case .j: canvas.pan(dx: 0, dy: -distance)
        case .k: canvas.pan(dx: 0, dy: distance)
        default: return false
        }
        return true
    }
}
