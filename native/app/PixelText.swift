import Cocoa
import Metal

/// Pixel values as text at high zoom. All glyphs come from one small texture and are drawn by the GPU, so a screen full of numbers costs
/// little more than an empty one.
final class PixelText {
    private struct Glyph { var origin: SIMD2<Float>; var size: SIMD2<Float>; var uv: SIMD4<Float>; var color: SIMD4<Float> }
    private static let characters = Array("0123456789.-+eEinfaABCDF ")
    private static let cell = CGSize(width: 48, height: 80), fontSize: CGFloat = 64 // atlas pixels
    static let smallestPixel: CGFloat = 50, largestPixel: CGFloat = 1024 // points per image pixel between which values are shown

    private let device: MTLDevice
    private let atlas: MTLTexture
    private let library: MTLLibrary
    private var pipelines: [UInt: MTLRenderPipelineState] = [:]
    private var advance: CGFloat = 0
    private var index: [Character: Int] = [:]

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Glyph { float2 origin; float2 size; float4 uv; float4 color; };
    struct Out { float4 position [[position]]; float2 uv; float4 color [[flat]]; };
    vertex Out text_vertex(uint v [[vertex_id]], uint i [[instance_id]], const device Glyph* glyphs [[buffer(0)]], constant float2& canvas [[buffer(1)]]) {
        const Glyph g = glyphs[i];
        const float2 corner = float2(v & 1, v >> 1);
        const float2 p = (g.origin + corner * g.size) / canvas * 2.0f - 1.0f;
        return {float4(p.x, -p.y, 0.0f, 1.0f), mix(g.uv.xy, g.uv.zw, corner), g.color};
    }
    fragment float4 text_fragment(Out in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear);
        const float2 t = atlas.sample(s, in.uv).rg; // glyph, shadow
        const float glyph = t.r * in.color.a, shadow = t.g * in.color.a * (1.0f - glyph);
        return float4(in.color.rgb * glyph, glyph + shadow);
    }
    """

    init?(device: MTLDevice) {
        self.device = device
        let columns = Self.characters.count, width = Int(Self.cell.width) * columns, height = Int(Self.cell.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: true)
        guard let library = try? device.makeLibrary(source: Self.source, options: nil), let atlas = device.makeTexture(descriptor: d) else { return nil }
        self.library = library
        self.atlas = atlas

        let font = NSFont.monospacedSystemFont(ofSize: Self.fontSize, weight: .medium)
        func render(shadow: Bool) -> [UInt8]? {
            var bytes = [UInt8](repeating: 0, count: width * height)
            let done = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                if shadow { context.setShadow(offset: CGSize(width: 3, height: -3), blur: 8, color: CGColor(gray: 1, alpha: 1)) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                for (i, c) in Self.characters.enumerated() {
                    NSAttributedString(string: String(c), attributes: [.font: font, .foregroundColor: NSColor.white]).draw(at: CGPoint(x: CGFloat(i) * Self.cell.width + 4, y: 2))
                }
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
            return done ? bytes : nil
        }
        guard let glyphs = render(shadow: false), let shadows = render(shadow: true) else { return nil }
        for (i, c) in Self.characters.enumerated() { index[c] = i }
        advance = NSAttributedString(string: "0", attributes: [.font: font]).size().width
        var level = zip(glyphs, shadows).flatMap { [$0, $1] }, w = width, h = height
        for mip in 0..<atlas.mipmapLevelCount {
            atlas.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: mip, withBytes: level, bytesPerRow: w * 2)
            let nw = max(1, w / 2), nh = max(1, h / 2)
            var next = [UInt8](repeating: 0, count: nw * nh * 2)
            for y in 0..<nh { for x in 0..<nw { for c in 0..<2 {
                let x1 = min(w - 1, 2 * x + 1), y1 = min(h - 1, 2 * y + 1)
                let sum = Int(level[(2 * y * w + 2 * x) * 2 + c]) + Int(level[(2 * y * w + x1) * 2 + c]) + Int(level[(y1 * w + 2 * x) * 2 + c]) + Int(level[(y1 * w + x1) * 2 + c])
                next[(y * nw + x) * 2 + c] = UInt8(sum / 4)
            } } }
            level = next; w = nw; h = nh
        }
    }

    private func pipeline(_ format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let p = pipelines[format.rawValue] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "text_vertex")
        d.fragmentFunction = library.makeFunction(name: "text_fragment")
        let c = d.colorAttachments[0]!
        c.pixelFormat = format
        c.isBlendingEnabled = true
        c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let p = try? device.makeRenderPipelineState(descriptor: d)
        pipelines[format.rawValue] = p
        return p
    }

    /// Glyph numbers of a value printed as the old app did: "%.5f", from 100,000 on "%6g". Written by hand because a screen can hold
    /// thousands of values and String(format:) alone would take most of a frame.
    private static let digitZero = 0, dot = 10, minus = 11
    static func glyphs(_ value: Float, into out: inout [Int]) {
        out.removeAll(keepingCapacity: true)
        guard value.isFinite, abs(value) <= 100000 else {
            for c in String(format: "%6g", value) { if let i = characters.firstIndex(of: c) { out.append(i) } }
            return
        }
        let scaled = (Double(abs(value)) * 100000).rounded(.toNearestOrEven)
        var n = Int(scaled), digits = 0
        if value.sign == .minus { out.append(minus) }
        let start = out.count
        while n > 0 || digits < 6 { // at least one digit before the point
            out.append(digitZero + n % 10)
            n /= 10
            digits += 1
            if digits == 5 { out.append(dot) }
        }
        out[start...].reverse()
    }
    static func text(_ value: Float) -> String { var g = [Int](); glyphs(value, into: &g); return String(g.map { characters[$0] }) }

    func encode(into encoder: MTLRenderCommandEncoder, canvas: CanvasView, image: LCImage, pixelFormat: MTLPixelFormat) {
        let session = canvas.session
        guard let current = session.currentImage else { return } // with Shift held `image` is the reference: its own values
        let matrix = canvas.transform.textureToNanogui(CanvasView.geometry(image), currentDisplayWindow: current.displayWindow)
        let pixel = CGFloat(matrix.a)
        guard pixel > Self.smallestPixel, pixel < Self.largestPixel, let pipeline = pipeline(pixelFormat) else { return }

        var channels = [String]()
        for c in image.channels(inGroup: session.currentChannelGroup) where channels.last != c { channels.append(c) }
        guard !channels.isEmpty else { return }
        let bytes = canvas.shiftDown && canvas.controlDown
        let fontSize = pixel / 6 * (channels.count > 4 ? 4 / CGFloat(channels.count) : 1)
        let alpha = Float(min(min(1, (pixel - Self.smallestPixel) / 30), (Self.largestPixel - pixel) / 256))
        let colors = channels.map { name -> SIMD4<Float> in
            var r: Float = 0, g: Float = 0, b: Float = 0
            session.color(ofChannel: name, red: &r, green: &g, blue: &b)
            return SIMD4(r, g, b, alpha)
        }

        let inverse = matrix.inverted, size = canvas.bounds.size
        let first = inverse.applying(.zero), last = inverse.applying(CGPoint(x: size.width, y: size.height))
        func visible(_ from: CGFloat, _ to: CGFloat, _ count: CGFloat) -> Range<Int> { // empty when the picture was moved out of the view
            let a = min(max(from.rounded(.down), 0), count), b = min(max(to.rounded(.up), 0), count)
            return Int(a)..<max(Int(a), Int(b))
        }
        let columns = visible(first.x, last.x, image.size.width), rows = visible(first.y, last.y, image.size.height)
        guard !columns.isEmpty, !rows.isEmpty else { return }

        let scale = fontSize / Self.fontSize, glyphSize = SIMD2(Float(Self.cell.width * scale), Float(Self.cell.height * scale))
        let step = Float(advance * scale), uStep = 1 / Float(Self.characters.count), middle = Float(channels.count - 1) / 2
        var glyphs = [Glyph]()
        glyphs.reserveCapacity(columns.count * rows.count * channels.count * 7)
        let bearing = Float(4 * scale), blank = Self.characters.count - 1
        var line = [Int]()
        line.reserveCapacity(16)
        func add(_ x: Float, _ y: Float, _ color: SIMD4<Float>) {
            var left = x - step * Float(line.count) / 2 - bearing
            for i in line {
                if i != blank { glyphs.append(Glyph(origin: SIMD2(left, y - glyphSize.y / 2), size: glyphSize, uv: SIMD4(Float(i) * uStep, 0, Float(i + 1) * uStep, 1), color: color)) }
                left += step
            }
        }
        let hex = "0123456789ABCDEF".map { index[$0]! }
        var values = [Float](repeating: 0, count: channels.count), byteValues = [UInt8](repeating: 0, count: channels.count)
        for y in rows { for x in columns {
            let p = matrix.applying(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)), px = Float(p.x), py = Float(p.y)
            if bytes {
                _ = session.readSRGBBytesX(x, y: y, image: image, into: &byteValues, capacity: channels.count)
                for i in channels.indices { line = [hex[Int(byteValues[i] >> 4)], hex[Int(byteValues[i] & 15)]]; add(px + (Float(i) - middle) * Float(fontSize) * 0.88 * 1.4, py, colors[i]) }
            } else {
                _ = session.readPixelX(x, y: y, image: image, applyInspection: true, into: &values, capacity: channels.count)
                for i in channels.indices { Self.glyphs(values[i], into: &line); add(px, py + (Float(i) - middle) * Float(fontSize), colors[i]) }
            }
        } }
        guard !glyphs.isEmpty, let buffer = device.makeBuffer(bytes: glyphs, length: glyphs.count * MemoryLayout<Glyph>.stride, options: .storageModeShared) else { return }
        var canvasSize = SIMD2(Float(size.width), Float(size.height))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&canvasSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.setFragmentTexture(atlas, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: glyphs.count)
    }
}
