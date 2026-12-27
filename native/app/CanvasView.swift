import Cocoa
import Metal
import QuartzCore

/// The picture. Draws only when something changed, at most once per screen refresh, and never waits for the GPU or a decode.
final class CanvasView: NSView {
    /// Everything one frame needs. Also used by the tests, which render it into a texture.
    struct Frame {
        var uniforms: PackedUniforms
        var image: LCTexture?
        var reference: LCTexture?
        var source: LCImage? // whose pixel values are written into large pixels
        var before: Before?
    }
    /// The reference left of the divider of the before/after slider.
    struct Before { var uniforms: PackedUniforms; var image: LCTexture?; var source: LCImage; var share: CGFloat }

    let session: LCSession
    let renderer: Renderer
    let lowDynamicRange: Bool
    let overlay = CanvasOverlay()
    private(set) lazy var markup = MarkupController(canvas: self)
    private(set) var transform = ViewTransform()
    var onFilesDropped: (([URL]) -> Void)?
    /// Pointer position in pixels of the shown image, or the zoom, changed.
    var onPointerOrZoomChanged: (() -> Void)?
    /// Where the pointer is, in pixels of the shown image, for the current zoom and position.
    var pointer: CGPoint? { pointerInView.flatMap(imagePoint) }
    private var pointerInView: CGPoint?
    /// The picture that is drawn under the pointer (with Shift, or left of the divider, that is the reference) and the pixel there.
    var pointed: (image: LCImage, at: CGPoint)? {
        guard let p = pointerInView, let current = session.currentImage else { return nil }
        let image = splitPair.map { p.x < divider * bounds.width ? $0.before : $0.after } ?? shownImages.image ?? current
        let at = transform.getImageCoords(Self.geometry(image), at: p, currentDisplayWindow: current.displayWindow)
        return at.x >= 0 && at.y >= 0 && at.x < image.size.width && at.y < image.size.height ? (image, at) : nil
    }

    private let metalLayer = CAMetalLayer()
    private var pixelText: PixelText? // made on a worker at start: compiling its shader on the first zoom would drop frames
    private var link: CADisplayLink?
    private var dirty = true
    private var framesInFlight = 0
    private(set) var framesDrawn = 0
    private var liveResize = false

    private enum Drag { case none, pan, zoom, crop, mark, divider }
    private var drag = Drag.none
    private var dragStart = CGPoint.zero
    private var lastPoint = CGPoint.zero
    private var cropKeyDown = false
    private(set) var borderKeyDown = false
    private(set) var shiftDown = false
    private(set) var controlDown = false

    init(session: LCSession, renderer: Renderer, lowDynamicRange: Bool) {
        self.session = session
        self.renderer = renderer
        self.lowDynamicRange = lowDynamicRange
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layerContentsPlacement = .topLeft // while a panel slides, the last frame stays put instead of being stretched
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = lowDynamicRange ? .bgra8Unorm : .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: lowDynamicRange ? CGColorSpace.sRGB : CGColorSpace.extendedSRGB)
        metalLayer.wantsExtendedDynamicRangeContent = !lowDynamicRange
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.isOpaque = false
        overlay.canvas = self
        overlay.isHidden = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        registerForDraggedTypes([.fileURL])
        let device = renderer.device
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = PixelText(device: device)
            DispatchQueue.main.async { self?.pixelText = text; self?.setNeedsDraw() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Picture")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var isFlipped: Bool { true } // all view maths has its origin at the top left
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Size

    override func layout() {
        super.layout()
        overlay.frame = bounds
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        transform.setCanvasSize(bounds.size, pixelRatio: Float(scale))
        refit()
        setNeedsDraw()
    }

    override func viewWillStartLiveResize() { super.viewWillStartLiveResize(); liveResize = true; metalLayer.presentsWithTransaction = true }
    override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); liveResize = false; metalLayer.presentsWithTransaction = false; setNeedsDraw() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        let link = displayLink(target: self, selector: #selector(tick))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
        updateDrawableSize()
    }

    // MARK: - Drawing

    private var pictureVisible: Bool { window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && bounds.width >= 1 && bounds.height >= 1 }

    func setNeedsDraw() {
        dirty = true
        if pictureVisible { link?.isPaused = false }
    }

    @objc private func occlusionChanged() { if dirty, pictureVisible { link?.isPaused = false } }

    @objc private func tick() {
        guard dirty, pictureVisible else { link?.isPaused = true; return }
        // The GPU is behind: skip this refresh instead of blocking the main thread in nextDrawable().
        guard framesInFlight < 2, let drawable = metalLayer.nextDrawable() else { return }
        dirty = false
        draw(drawable)
    }

    private func draw(_ drawable: CAMetalDrawable) {
        let frame = makeFrame()
        updateOverlay()
        guard let commands = renderer.commandQueue.makeCommandBuffer(), encode(frame, into: drawable.texture, commands: commands) else { return }
        framesInFlight += 1
        framesDrawn += 1
        commands.addCompletedHandler { [weak self] _ in DispatchQueue.main.async { self?.framesInFlight -= 1 } }
        if liveResize {
            // Keeps picture and window edge together while the window is being resized.
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
    }

    /// Draws a frame into any texture of the layer's kind.
    func encode(_ frame: Frame, into target: MTLTexture, commands: MTLCommandBuffer) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        defer { encoder.endEncoding() }
        func draw(_ uniforms: PackedUniforms, _ image: LCTexture?, _ reference: LCTexture?, _ source: LCImage?) throws {
            try renderer.encode(into: encoder, uniforms: uniforms, image: image, reference: reference, colormap: session.falseColorMap,
                                minFilter: session.minFilter.rawValue, magFilter: magnification.rawValue, pixelFormat: target.pixelFormat)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            if image != nil, let source { pixelText?.encode(into: encoder, canvas: self, image: source, pixelFormat: target.pixelFormat) }
        }
        do {
            guard let before = frame.before else { try draw(frame.uniforms, frame.image, frame.reference, frame.source); return true }
            let at = min(max(Int((CGFloat(target.width) * before.share).rounded()), 0), target.width)
            if at < target.width { encoder.setScissorRect(MTLScissorRect(x: at, y: 0, width: target.width - at, height: target.height)); try draw(frame.uniforms, frame.image, nil, frame.source) }
            if at > 0 { encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: at, height: target.height)); try draw(before.uniforms, before.image, nil, before.source) }
            return true
        } catch {
            NSLog("Lucent: drawing failed: \(error.localizedDescription)")
            return false
        }
    }

    static func geometry(_ image: LCImage) -> ViewImageGeometry { ViewImageGeometry(size: image.size, dataWindow: image.dataWindow, displayWindow: image.displayWindow) }

    /// Shift shows the reference, Ctrl the image alone, both together change nothing here (they switch the pixel values to bytes).
    var shownImages: (image: LCImage?, reference: LCImage?) {
        let current = session.currentImage, reference = session.referenceImage
        if splitPair != nil { return (current, nil) }
        if shiftDown != controlDown {
            if shiftDown, let reference { return (reference, nil) }
            return (current, controlDown ? nil : reference)
        }
        return (current, reference == current ? nil : reference)
    }

    /// Reference and selected image while the before/after slider shows both. Holding Shift or Ctrl shows one of them alone, as without it.
    var splitPair: (before: LCImage, after: LCImage)? {
        guard session.comparesSeparately, shiftDown == controlDown, let after = session.currentImage, let before = session.referenceImage, before !== after else { return nil }
        return (before, after)
    }
    /// Place of the divider, as a share of the width.
    var divider: CGFloat = 0.5 { didSet { divider = min(max(divider, 0), 1); if divider != oldValue { setNeedsDraw(); window?.invalidateCursorRects(for: self) } } }

    func makeFrame() -> Frame {
        let (image, reference) = shownImages
        var frame = makeFrame(image, reference)
        if let pair = splitPair {
            let before = makeFrame(pair.before, nil)
            frame.before = Before(uniforms: before.uniforms, image: before.image, source: pair.before, share: divider)
        }
        return frame
    }
    private func makeFrame(_ image: LCImage?, _ reference: LCImage?) -> Frame {
        let window = session.currentImage?.displayWindow // both images are placed relative to the selected one
        let group = session.currentChannelGroup
        let imageTexture = image.flatMap { session.texture(for: $0, channelGroup: group) }
        let referenceTexture = reference.flatMap { session.texture(for: $0, channelGroup: group) }

        func uv(_ image: LCImage?) -> (scale: SIMD2<Float>, offset: SIMD2<Float>) {
            let m = transform.transform(image.map(Self.geometry), currentDisplayWindow: window).inverted
            return (SIMD2(m.a, m.d), SIMD2(m.tx, m.ty))
        }
        let imageUV = uv(image), referenceUV = uv(reference)

        var cropMin = SIMD2<Float>(repeating: -.infinity), cropMax = SIMD2<Float>(repeating: .infinity)
        if session.hasCrop, let image, image.size.width > 0, image.size.height > 0 {
            let crop = session.crop.offsetBy(dx: image.displayWindow.minX - image.dataWindow.minX, dy: image.displayWindow.minY - image.dataWindow.minY)
            cropMin = SIMD2(Float(crop.minX / image.size.width), Float(crop.minY / image.size.height))
            cropMax = SIMD2(Float(crop.maxX / image.size.width), Float(crop.maxY / image.size.height))
        }
        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
        session.getBackgroundRed(&r, green: &g, blue: &b, alpha: &a)
        let mask = session.channelMask
        let on = { (m: LCChannelMask) -> Float in mask.contains(m) ? 1 : 0 }
        let pixels = metalLayer.drawableSize
        let uniforms = PackedUniforms(
            pixelSize: SIMD2(2 / Float(pixels.width), 2 / Float(pixels.height)),
            imageScale: imageUV.scale, imageOffset: imageUV.offset, referenceScale: referenceUV.scale, referenceOffset: referenceUV.offset,
            exposure: session.exposure, offset: session.offset, gamma: session.gamma, colorMultiplier: session.colorMultiplier,
            brightnessLimit: session.brightnessLimit, rolloffStops: session.brightnessRolloff, clipToLdr: session.clipToLdr,
            tonemap: session.tonemap.rawValue, metric: session.metric.rawValue, channelConfig: imageTexture?.layout.rawValue ?? LCChannelLayout.RGBA.rawValue,
            hasImage: imageTexture != nil, hasReference: referenceTexture != nil,
            channelMask: SIMD4(on(.red), on(.green), on(.blue), on(.alpha)), cropMin: cropMin, cropMax: cropMax,
            background: SIMD4(r * a, g * a, b * a, a))
        return Frame(uniforms: uniforms, image: imageTexture, reference: referenceTexture, source: image)
    }

    func updateOverlay() {
        let needed = overlay.hasContent
        if overlay.isHidden == needed { overlay.isHidden = !needed }
        if needed { overlay.needsDisplay = true }
    }

    // MARK: - View commands

    var zoom: CGFloat { CGFloat(transform.matrix.a) }

    private func changed() {
        if markup.isTyping { markup.finishText() } // the field does not move with the picture
        setNeedsDraw()
        onPointerOrZoomChanged?()
    }
    func pan(dx: CGFloat, dy: CGFloat) { if dx == 0, dy == 0 { return }; followsFit = false; transform.translate(dx: Float(dx), dy: Float(dy)); changed() }
    func zoom(steps: CGFloat, around point: CGPoint? = nil) { if steps == 0 { return }; followsFit = false; transform.scale(Float(steps), around: point ?? CGPoint(x: bounds.midX, y: bounds.midY)); changed() }
    func resetZoom() { followsFit = false; transform.resetTransform(); changed() }
    /// True from "zoom to fit" until the user zooms or moves the picture: window and panels may change size, the picture keeps filling its place.
    private(set) var followsFit = false
    private var fills = false // the user asked to fill the view, however small the picture is
    func fit() { place(filling: true) }
    /// The first look at a picture: all of it, as large as the view allows. An icon is enlarged only to `largestFirstLook`.
    func showWhole() { place(filling: false) }
    static let largestFirstLook: Float = 4 // screen pixels per image pixel
    private func place(filling: Bool) {
        guard let image = session.currentImage, image.loaded else { return }
        transform.fitImageToScreen(Self.geometry(image))
        if !filling, transform.matrix.a > Self.largestFirstLook { transform.resetTransform(); transform.scale(8 * log2(Self.largestFirstLook), around: CGPoint(x: bounds.midX, y: bounds.midY)) }
        followsFit = true
        fills = filling
        changed()
    }
    /// The view, the picture or the panels changed their size.
    func refit() { if session.autoFit { fit() } else if followsFit { place(filling: fills) } }
    /// A picture that was enlarged to fit is smoothed; zoomed by hand it shows its exact pixels.
    private var magnification: LCInterpolation { followsFit && session.magFilter == .nearest && zoom > 1 && zoom < 4 ? .bilinear : session.magFilter }

    func imagePoint(at point: CGPoint) -> CGPoint? {
        guard let image = session.currentImage else { return nil }
        return transform.getImageCoords(Self.geometry(image), at: point, currentDisplayWindow: image.displayWindow)
    }

    /// Column of the current image's data window under a point of the view.
    func imagePosition(x: CGFloat) -> CGFloat? {
        guard let image = session.currentImage else { return nil }
        return transform.textureToNanogui(Self.geometry(image), currentDisplayWindow: image.displayWindow).inverted.applying(CGPoint(x: x, y: 0)).x
    }

    // MARK: - Keys that act while held

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let shift = flags.contains(.shift), control = flags.contains(.control)
        guard shift != shiftDown || control != controlDown, !(markup.isActive && (shift || control)) else { return } // while drawing, Shift keeps lines straight
        shiftDown = shift
        controlDown = control
        setNeedsDraw()
        onPointerOrZoomChanged?() // another picture lies under the pointer now
    }
    func setBorderKey(_ down: Bool) { if borderKeyDown != down { borderKeyDown = down; setNeedsDraw() } }
    func setCropKey(_ down: Bool) { cropKeyDown = down }
    func releaseHeldKeys() { cropKeyDown = false; setBorderKey(false); modifiersChanged([]) }

    // MARK: - Mouse

    private func position(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func factor(_ event: NSEvent) -> CGFloat { event.modifierFlags.contains(.shift) ? 1 / 8 : event.modifierFlags.contains(.control) ? 8 : 1 }

    override func mouseDown(with event: NSEvent) {
        let wasTyping = markup.isTyping // the next line ends typing
        window?.makeFirstResponder(self)
        guard session.currentImage != nil else { return }
        let point = position(event)
        if splitPair != nil, abs(point.x - divider * bounds.width) <= Self.dividerGrab { begin(.divider, event); return }
        if markup.isActive, markup.mouseDown(at: point, clicks: event.clickCount, wasTyping: wasTyping) { begin(.mark, event); return }
        begin(cropKeyDown ? .crop : .pan, event)
    }
    static let dividerGrab: CGFloat = 8
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2, session.currentImage != nil { begin(cropKeyDown ? .crop : .zoom, event) } }
    private func begin(_ kind: Drag, _ event: NSEvent) { drag = kind; dragStart = position(event); lastPoint = dragStart }

    override func mouseDragged(with event: NSEvent) { dragged(event) }
    override func otherMouseDragged(with event: NSEvent) { dragged(event) }
    private func dragged(_ event: NSEvent) {
        let point = position(event), dx = (point.x - lastPoint.x) * factor(event), dy = (point.y - lastPoint.y) * factor(event)
        lastPoint = point
        pointerInView = point
        switch drag {
        case .none: return
        case .pan: pan(dx: dx, dy: dy)
        case .zoom: zoom(steps: dy / 8, around: dragStart)
        case .crop: updateCrop(to: point)
        case .mark: markup.mouseDragged(to: point, shift: event.modifierFlags.contains(.shift))
        case .divider: divider = point.x / max(bounds.width, 1)
        }
    }

    private static let minimumCropDrag: CGFloat = 3 // points; a shorter drag is a click, which removes the crop
    private func updateCrop(to point: CGPoint) {
        guard let image = session.currentImage, hypot(point.x - dragStart.x, point.y - dragStart.y) >= Self.minimumCropDrag else { return }
        let a = transform.getDisplayWindowCoords(Self.geometry(image), at: dragStart, currentDisplayWindow: image.displayWindow)
        let b = transform.getDisplayWindowCoords(Self.geometry(image), at: point, currentDisplayWindow: image.displayWindow)
        session.crop = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)
        changed()
    }

    override func mouseUp(with event: NSEvent) { ended(event) }
    override func otherMouseUp(with event: NSEvent) { ended(event) }
    private func ended(_ event: NSEvent) {
        let point = position(event)
        if drag == .mark { markup.mouseUp() }
        if drag == .crop, hypot(point.x - dragStart.x, point.y - dragStart.y) < Self.minimumCropDrag { session.hasCrop = false; setNeedsDraw() }
        drag = .none
    }

    /// Two fingers move the picture, as in Preview; pinch, or scrolling with Cmd or Opt held, zooms. Off: scrolling zooms, as in tev.
    var scrollMoves = false
    override func scrollWheel(with event: NSEvent) {
        if scrollMoves, event.hasPreciseScrollingDeltas, event.modifierFlags.isDisjoint(with: [.command, .option]) {
            pan(dx: event.scrollingDeltaX * factor(event), dy: event.scrollingDeltaY * factor(event))
            return
        }
        // With Shift held macOS turns an ordinary wheel sideways.
        let turned = event.scrollingDeltaY == 0 && event.modifierFlags.contains(.shift) ? event.scrollingDeltaX : event.scrollingDeltaY
        let steps = turned * (event.hasPreciseScrollingDeltas ? 0.1 : 1) * factor(event)
        if steps != 0 { zoom(steps: steps, around: position(event)) }
    }
    override func magnify(with event: NSEvent) {
        let ratio = max(0.1, 1 + event.magnification)
        zoom(steps: 8 * log2(ratio), around: position(event)) // eight steps double the size
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if markup.isActive, markup.tool != nil { addCursorRect(bounds, cursor: markup.tool == .text ? .iBeam : .crosshair) }
        if splitPair != nil { addCursorRect(NSRect(x: divider * bounds.width - Self.dividerGrab, y: 0, width: 2 * Self.dividerGrab, height: bounds.height), cursor: .resizeLeftRight) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { pointerInView = position(event); onPointerOrZoomChanged?() }
    override func mouseExited(with event: NSEvent) { pointerInView = nil; onPointerOrZoomChanged?() }

    // MARK: - Dropped files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }
}

/// Undo and redo from the Edit menu, while no text is being typed.
extension CanvasView: NSMenuItemValidation {
    @objc func undo(_ sender: Any?) { if markup.isTyping { window?.firstResponder?.undoManager?.undo() } else { markup.undo() } }
    @objc func redo(_ sender: Any?) { if markup.isTyping { window?.firstResponder?.undoManager?.redo() } else { markup.redo() } }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return markup.isTyping || markup.current?.canUndo == true
        case #selector(redo(_:)): return markup.isTyping || markup.current?.canRedo == true
        default: return true
        }
    }
}
