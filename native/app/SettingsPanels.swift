import Cocoa

/// Popover behind the "HDR" button.
final class HDRPanel: Panel {
    private let session: LCSession
    private let range = Controls.label("", color: .secondaryLabelColor)
    private let clip = NSSwitch()
    private var limit: SliderRow!, rolloff: SliderRow!
    private let imageLevel = Controls.label("", color: .secondaryLabelColor)

    init(session: LCSession) {
        self.session = session
        super.init(frame: .zero)
        let s = session
        clip.controlSize = .small
        clip.setAccessibilityLabel("Preview without HDR")
        clip.onAction { [unowned self] in s.clipToLdr = clip.state == .on }
        limit = SliderRow("Brightness limit", symbol: "sun.max.trianglebadge.exclamationmark", names: 100, unit: "stops", neutral: 8, range: 0...8, value: 8, format: "%+.2f", tooltip: "Maximum displayed brightness of the image. The limit is soft in the sense that the image will gradually approach the limit but not get clipped sharply at it unless the rolloff is set to zero.") { s.brightnessLimit = $0 }
        rolloff = SliderRow("Rolloff range", symbol: "chart.line.downtrend.xyaxis", names: 100, unit: "stops", neutral: 2, range: 0...10, value: 2, format: "%+.2f", tooltip: "How far away from the limit the brightness rolloff begins. A value of 0 means a hard limit, while higher values mean a softer rolloff.") { s.brightnessRolloff = $0 }
        let level = Controls.label("Set by macOS", color: .secondaryLabelColor), levelHelp = "macOS does not support absolute brightness rendering, so the white level cannot be changed here. The command line option --white-level scales the picture instead."
        let imageHelp = "Lucent's best guess of the image's reference white level (aka. paper white) in nits (cd/m²). This value represents the brightness a pixel value of 1.0 is meant to represent.\n\nMany formats do not store it. When an image has unambiguous metadata, e.g. uses the PQ transfer function, Lucent can determine the white level reliably."
        fill([[Panel.title("HDR", "How bright a picture may get. +1 stop doubles it."), limit, rolloff,
               PanelRow("display", "Preview without HDR", names: nil, clip, tooltip: "Cuts off everything brighter than white, as a display without HDR does. There is nothing to cut off on a display that has none.\n\nShortcut: U")],
              [PanelRow("macbook", "This display", names: 100, range), PanelRow("circle.lefthalf.filled", "Display white", names: 100, level, tooltip: levelHelp), PanelRow("photo", "Image white", names: 100, imageLevel, tooltip: imageHelp)]], width: 330)
        update()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func update() {
        let screen = window?.parent?.screen ?? NSScreen.main
        let hdr = (screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) >= 2, wide = screen?.canRepresent(.p3) == true
        range.stringValue = hdr ? "HDR" : wide ? "Wide colors, no HDR" : "No HDR"
        clip.isEnabled = hdr
        clip.state = session.clipToLdr ? .on : .off
        limit.show(session.brightnessLimit)
        rolloff.show(session.brightnessRolloff)
        imageLevel.stringValue = String(format: "%g nits, best guess", Double(session.currentImage?.whiteLevel ?? 80)) // Double: a bare 80 would be passed on as an integer and read as garbage
    }
}

/// Popover behind the "Colors" button: inspection colour space and background.
final class ColorsPanel: Panel {
    private let session: LCSession
    private let transfer = NSPopUpButton(), primaries = NSPopUpButton()
    private var chroma: [NSTextField] = []
    private let adapt = NSSwitch(), premultiplied = NSSwitch()
    private let well = NSColorWell()
    private var alpha: SliderRow!

    init(session: LCSession) {
        self.session = session
        super.init(frame: .zero)
        let s = session
        let help = "The color space of the pixel values: those under the pointer, those shown when zoomed in, and the histogram.\n\nThe picture itself is always shown in its true colors, whatever is chosen here."
        transfer.addItems(withTitles: LCSession.transferNames)
        primaries.addItems(withTitles: LCSession.primariesNames)
        transfer.setAccessibilityLabel("Transfer")
        primaries.setAccessibilityLabel("Primaries")
        transfer.onAction { [unowned self] in s.inspectionTransfer = transfer.indexOfSelectedItem }
        primaries.onAction { [unowned self] in s.inspectionPrimaries = primaries.indexOfSelectedItem }
        let names: CGFloat = 76, axes = ["x", "y"].map { t -> NSTextField in let l = Controls.label(t, size: 11, color: .secondaryLabelColor); l.alignment = .right; return l }
        var table: [NSView] = [PanelRow(nil, "", names: names, Controls.row(axes))]
        for (i, (name, color)) in [("Red", NSColor.systemRed), ("Green", .systemGreen), ("Blue", .systemBlue), ("White", .white)].enumerated() {
            let pair = (0..<2).map { axis -> NSTextField in
                let f = Controls.number(0, format: "%.5f") { [unowned self] in if $0.isFinite { s.setInspectionChroma($0, at: i * 2 + axis) } else { update() } }
                f.setAccessibilityLabel("\(name) \(axis == 0 ? "x" : "y")")
                return f
            }
            chroma += pair
            table.append(PanelRow("circle.fill", name, names: names, Controls.row(pair), tint: color, tooltip: "Where this color lies in the CIE 1931 diagram."))
        }
        for (b, name) in [(adapt, "Adapt to white point"), (premultiplied, "Multiply by alpha")] { b.controlSize = .small; b.setAccessibilityLabel(name) }
        adapt.onAction { [unowned self] in s.inspectionAdaptsWhitePoint = adapt.state == .on }
        premultiplied.onAction { [unowned self] in s.inspectionPremultipliedAlpha = premultiplied.state == .on }

        well.setAccessibilityLabel("Background color")
        well.onAction { [unowned self] in setBackground() }
        well.heightAnchor.constraint(equalToConstant: 22).isActive = true
        alpha = SliderRow("Opacity", symbol: "checkerboard.rectangle", names: names, neutral: 0, range: 0...1, value: 0, format: "%.2f", tooltip: "How much of the background color shows behind transparent parts and around the image.") { [unowned self] in setBackground(alpha: min(max($0, 0), 1)) }

        fill([[Panel.title("Background", "Behind transparent parts and around the picture."), PanelRow("paintpalette", "Color", names: names, well), alpha],
              [Panel.title("Pixel values", "Changes the numbers you read, not the picture.", tooltip: help), PanelRow("point.topleft.down.to.point.bottomright.curvepath", "Transfer", names: names, transfer, tooltip: "The curve between light and number."), PanelRow("triangle", "Primaries", names: names, primaries, tooltip: "What pure red, green and blue are.")],
              table,
              [PanelRow("circle.dotted", "Adapt to white point", names: nil, adapt, tooltip: "Adapts from D65, which Lucent uses inside, to the white point chosen here (Bradford). On: relative colorimetric. Off: absolute colorimetric."),
               PanelRow("square.on.square.intersection.dashed", "Multiply by alpha", names: nil, premultiplied, tooltip: "Shows the values multiplied by the transparency (premultiplied alpha).")]], width: 300)
        update()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private func setBackground(alpha newAlpha: Float? = nil) {
        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
        session.getBackgroundRed(&r, green: &g, blue: &b, alpha: &a)
        let c = (well.color.usingColorSpace(.extendedSRGB) ?? .black)
        // Choosing a colour while the background is still transparent makes it visible.
        let value = newAlpha ?? (a == 0 ? 1 : a)
        session.setBackgroundRed(Self.linear(c.redComponent), green: Self.linear(c.greenComponent), blue: Self.linear(c.blueComponent), alpha: value)
    }
    // The picture is blended in linear light; the color well speaks sRGB.
    private static func linear(_ v: CGFloat) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
    private static func encoded(_ v: Float) -> CGFloat { CGFloat(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) }

    func update() {
        transfer.selectItem(at: session.inspectionTransfer)
        primaries.selectItem(at: session.inspectionPrimaries)
        for (i, f) in chroma.enumerated() where f.currentEditor() == nil { f.stringValue = String(format: "%.5f", session.inspectionChroma(at: i)) }
        adapt.state = session.inspectionAdaptsWhitePoint ? .on : .off
        premultiplied.state = session.inspectionPremultipliedAlpha ? .on : .off
        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
        session.getBackgroundRed(&r, green: &g, blue: &b, alpha: &a)
        if !well.isActive { well.color = NSColor(srgbRed: Self.encoded(r), green: Self.encoded(g), blue: Self.encoded(b), alpha: 1) }
        alpha.show(a)
    }
}
