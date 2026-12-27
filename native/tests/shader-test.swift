// The new picture shader against the original one, on the GPU, without a window. The original text is read from ../src/UberShader.cpp and its
// arguments are bound by name, as nanogui does. Usage: shader-test [pixels|speed]
import Foundation
import Metal

var failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { failures += 1; if failures < 20 { print("FAIL", what()) } } }
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!, renderer = try! Renderer(device: device)
let parts = Set(CommandLine.arguments.dropFirst())
var random = SystemRandomNumberGenerator()
struct Seeded: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; let x = (s ^ (s >> 33)) &* 0xff51afd7ed558ccd; return x ^ (x >> 33) } }
var rng = Seeded(s: 42)

// MARK: original shader
let source = try! String(contentsOfFile: "../src/UberShader.cpp", encoding: .utf8)
let metalPart = source[source.range(of: "#elif defined(NANOGUI_USE_METAL)")!.upperBound...]
func cut(after name: String) -> String { let a = metalPart[metalPart.range(of: "auto \(name) =")!.upperBound...], b = a[a.range(of: "R\"(")!.upperBound...]; return "#include <metal_stdlib>\n" + b[..<b.range(of: ")\";")!.lowerBound] }
let oldPipeline: MTLRenderPipelineState, oldReflection: MTLRenderPipelineReflection
do {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = try! device.makeLibrary(source: cut(after: "vertexShader"), options: nil).makeFunction(name: "vertex_main")
    d.fragmentFunction = try! device.makeLibrary(source: cut(after: "fragmentShader"), options: nil).makeFunction(name: "fragment_main")
    d.colorAttachments[0].pixelFormat = .rgba32Float
    var r: MTLAutoreleasedRenderPipelineReflection?
    oldPipeline = try! device.makeRenderPipelineState(descriptor: d, options: [.bindingInfo, .bufferTypeInfo], reflection: &r)
    oldReflection = r!
}
func sampler(_ min: Int, _ mag: Int) -> MTLSamplerState {
    let d = MTLSamplerDescriptor()
    d.minFilter = min == 0 ? .nearest : .linear; d.magFilter = mag == 0 ? .nearest : .linear; d.mipFilter = min == 2 ? .linear : .notMipmapped
    return device.makeSamplerState(descriptor: d)!
}

struct Setup { // one set of parameters, given to both shaders
    var u: PackedUniforms, image: MTLTexture?, reference: MTLTexture?, layout: Int, min: Int, mag: Int
}
func target(_ w: Int, _ h: Int, _ f: MTLPixelFormat, _ mode: MTLStorageMode = .shared) -> MTLTexture { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = mode; return device.makeTexture(descriptor: d)! }
let colormap: MTLTexture = { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 256, height: 1, mipmapped: false), t = device.makeTexture(descriptor: d)!; let v = (0..<256).flatMap { i -> [Float] in let x = Float(i) / 255; return [x, x * x, 1 - x, 1] }; t.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0, withBytes: v, bytesPerRow: 4096); return t }()
let zeroDither: MTLTexture = { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 8, height: 8, mipmapped: false), t = device.makeTexture(descriptor: d)!; t.replace(region: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0, withBytes: [Float](repeating: 0, count: 64), bytesPerRow: 32); return t }()

func drawOld(_ s: Setup, _ out: MTLTexture, _ c: MTLCommandBuffer) {
    let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = out; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
    let e = c.makeRenderCommandEncoder(descriptor: pass)!, u = s.u
    e.setRenderPipelineState(oldPipeline)
    let corners: [Float] = [-1, -1, 1, -1, 1, 1, 1, 1, -1, 1, -1, -1]
    func bytes(_ name: String) -> [UInt8] {
        func f(_ v: [Float]) -> [UInt8] { v.withUnsafeBytes(Array.init) }
        func i(_ v: Float) -> [UInt8] { [Int32(v)].withUnsafeBytes(Array.init) }
        switch name {
        case "position": return f(corners)
        case "pixelSize": return f([u.pixelCheckerDither.x, u.pixelCheckerDither.y]); case "checkerSize": return f([u.pixelCheckerDither.z, u.pixelCheckerDither.w]); case "ditherSize": return f([8])
        case "imageScale": return f([u.imageTransform.x, u.imageTransform.y]); case "imageOffset": return f([u.imageTransform.z, u.imageTransform.w])
        case "referenceScale": return f([u.referenceTransform.x, u.referenceTransform.y]); case "referenceOffset": return f([u.referenceTransform.z, u.referenceTransform.w])
        case "hasImage": return [s.image == nil ? 0 : 1]; case "hasReference": return [s.reference == nil ? 0 : 1]; case "channelConfig": return i(Float(s.layout))
        case "exposure": return f([u.exposureOffsetGammaMultiplier.x]); case "offset": return f([u.exposureOffsetGammaMultiplier.y]); case "gamma": return f([u.exposureOffsetGammaMultiplier.z]); case "colorMultiplier": return f([u.exposureOffsetGammaMultiplier.w])
        case "brightnessLimit": return f([u.brightnessRolloffClipTonemap.x]); case "rolloffStops": return f([u.brightnessRolloffClipTonemap.y]); case "clipToLdr": return [u.brightnessRolloffClipTonemap.z != 0 ? 1 : 0]; case "tonemap": return i(u.brightnessRolloffClipTonemap.w)
        case "metric": return i(u.metricChannelHasImageHasReference.x)
        case "channelMask": return f([u.channelMask.x, u.channelMask.y, u.channelMask.z, u.channelMask.w]); case "cropMin": return f([u.cropMinMax.x, u.cropMinMax.y]); case "cropMax": return f([u.cropMinMax.z, u.cropMinMax.w]); case "bgColor": return f([u.background.x, u.background.y, u.background.z, u.background.w])
        default: fatalError("unknown argument \(name)")
        }
    }
    let linear = sampler(1, 1), nearest = sampler(0, 0), picture = sampler(s.min, s.mag)
    for b in oldReflection.vertexBindings where b.isUsed && b.type == .buffer { let v = bytes(b.name); e.setVertexBytes(v, length: v.count, index: b.index) }
    for b in oldReflection.fragmentBindings where b.isUsed {
        switch b.type {
        case .buffer: let v = bytes(b.name); e.setFragmentBytes(v, length: v.count, index: b.index)
        case .texture: e.setFragmentTexture(["image": s.image ?? colormap, "reference": s.reference ?? colormap, "colormap": colormap, "ditherMatrix": zeroDither][b.name]!, index: b.index)
        case .sampler: e.setFragmentSamplerState(["image_sampler": picture, "reference_sampler": picture, "colormap_sampler": linear, "ditherMatrix_sampler": nearest][b.name]!, index: b.index)
        default: fatalError()
        }
    }
    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    e.endEncoding()
}
func drawNew(_ s: Setup, _ out: MTLTexture, _ c: MTLCommandBuffer) {
    let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = out; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
    let e = c.makeRenderCommandEncoder(descriptor: pass)!
    try! renderer.encode(into: e, uniforms: s.u, imageTexture: s.image, imageLayout: s.layout, referenceTexture: s.reference, colormap: colormap, minFilter: s.min, magFilter: s.mag, pixelFormat: out.pixelFormat)
    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    e.endEncoding()
}
func picture(_ w: Int, _ h: Int, channels: Int) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: [1: .r32Float, 2: .rg32Float, 4: .rgba32Float][channels]!, width: w, height: h, mipmapped: true), t = device.makeTexture(descriptor: d)!
    let special: [Float] = [0, 1, -1, 0.5, 64, -3, 1e-7, 1000, 0.18]
    let v = (0..<w * h * channels).map { i -> Float in i % channels == channels - 1 && channels > 1 ? Float.random(in: 0...1, using: &rng) : i % 11 == 0 ? special[(i / 11) % special.count] : Float.random(in: -0.5...4, using: &rng) }
    t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: v, bytesPerRow: w * channels * 4)
    let c = queue.makeCommandBuffer()!, b = c.makeBlitCommandEncoder()!; b.generateMipmaps(for: t); b.endEncoding(); c.commit(); c.waitUntilCompleted()
    return t
}

if parts.isEmpty || parts.contains("pixels") {
    let w = 320, h = 200, a = target(w, h, .rgba32Float), b = target(w, h, .rgba32Float)
    let images = [1: (picture(97, 61, channels: 1), picture(80, 70, channels: 1)), 2: (picture(97, 61, channels: 2), picture(80, 70, channels: 2)), 4: (picture(97, 61, channels: 4), picture(80, 70, channels: 4))]
    let widths = [0: 1, 1: 2, 2: 4, 3: 2, 4: 4, 5: 4]
    var where_ = [String: (Int, Float)](), example = [String: String]()
    var compared = 0, different = 0, worst: Float = 0, nonzero = 0, sets = 0
    var va = [Float](repeating: 0, count: w * h * 4), vb = va
    for tonemap in 0..<3 { for metric in 0..<5 { for layout in 0..<6 { for hasReference in [false, true] { for filter in 0..<3 {
        if !hasReference && metric > 0 { continue } // the metric is not used without a reference
        for variant in 0..<4 {
            func r(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &rng) }
            let zoom = [0.6, 1.7, 0.2, 5][variant] as Float, pair = images[widths[layout]!]!
            let mask: SIMD4<Float> = variant == 0 ? SIMD4(repeating: 1) : SIMD4((0..<4).map { _ in Bool.random(using: &rng) ? 1 : 0 })
            let u = PackedUniforms(pixelSize: SIMD2(2 / Float(w), 2 / Float(h)), imageScale: SIMD2(0.5 * zoom, -0.5 * zoom), imageOffset: SIMD2(0.5 + r(-0.2...0.2), 0.5), referenceScale: SIMD2(0.6 * zoom, -0.55 * zoom), referenceOffset: SIMD2(0.5, 0.5 + r(-0.2...0.2)),
                                   exposure: variant == 0 ? 0 : r(-4...4), offset: variant == 0 ? 0 : r(-0.5...0.5), gamma: variant == 0 ? 2.2 : r(0.3...4), colorMultiplier: variant == 3 ? 2 : 1, brightnessLimit: variant == 0 ? 8 : r(0...8), rolloffStops: variant == 2 ? 0 : r(0.1...5), clipToLdr: variant == 1,
                                   tonemap: tonemap, metric: metric, channelConfig: layout, hasImage: true, hasReference: hasReference, channelMask: mask,
                                   cropMin: variant == 2 ? SIMD2(0.2, 0.3) : SIMD2(repeating: -.infinity), cropMax: variant == 2 ? SIMD2(0.7, 0.8) : SIMD2(repeating: .infinity), background: variant == 3 ? SIMD4(0.2, 0.1, 0.3, 0.6) : .zero)
            let s = Setup(u: u, image: pair.0, reference: hasReference ? pair.1 : nil, layout: layout, min: filter, mag: (filter + variant) % 3)
            let c = queue.makeCommandBuffer()!; drawOld(s, a, c); drawNew(s, b, c); c.commit(); c.waitUntilCompleted()
            a.getBytes(&va, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0); b.getBytes(&vb, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            sets += 1
            for i in 0..<va.count { compared += 1; if va[i] != 0 { nonzero += 1 }; if va[i].bitPattern != vb[i].bitPattern && !(va[i].isNaN && vb[i].isNaN) && va[i] != vb[i] { different += 1; let e = abs(va[i] - vb[i]) / max(1, abs(va[i])); worst = max(worst, e); let k = "tonemap \(tonemap) reference \(hasReference) metric \(metric) layout \(layout) filter \(filter)/\((filter + variant) % 3) variant \(variant)"; let old = where_[k] ?? (0, 0); where_[k] = (old.0 + 1, max(old.1, e)); if e == max(old.1, e) { example[k] = "old \(va[i]) new \(vb[i])" } } }
        }
    } } } } }
    print("shader: \(sets) parameter sets, \(compared) values compared (\(nonzero) not zero), \(different) different, largest relative difference \(worst)")
    for (k, v) in where_.sorted(by: { $0.value.0 > $1.value.0 }).prefix(12) { print("  ", k, v, example[k]!) }
    print("  sets with differences:", where_.count)
    check(nonzero > compared / 4, "pictures are mostly empty")
    check(different == 0, "\(different) values differ")
}

if parts.isEmpty || parts.contains("speed") { // pan at the size of the owner's external display
    let w = 5120, h = 2800, out = target(w, h, .rgba16Float, .private)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 6024, height: 4024, mipmapped: true); d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
    let big = device.makeTexture(descriptor: d)!, c0 = queue.makeCommandBuffer()!, pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = big; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.3, green: 0.4, blue: 0.5, alpha: 1); c0.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
    let b0 = c0.makeBlitCommandEncoder()!; b0.generateMipmaps(for: big); b0.endEncoding(); c0.commit(); c0.waitUntilCompleted()
    var gpu = [Double](), cpu = [Double](), wall = [Double]()
    for i in 0..<200 {
        let u = PackedUniforms(pixelSize: SIMD2(2 / Float(w), 2 / Float(h)), imageScale: SIMD2(0.5, -0.5), imageOffset: SIMD2(0.5 + Float(i) / 5000, 0.5), tonemap: 0, metric: 0, channelConfig: 2, hasImage: true)
        let t = CFAbsoluteTimeGetCurrent(), c = queue.makeCommandBuffer()!
        drawNew(Setup(u: u, image: big, reference: nil, layout: 2, min: 2, mag: 0), out, c); c.commit(); cpu.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
        c.waitUntilCompleted(); wall.append((CFAbsoluteTimeGetCurrent() - t) * 1000); gpu.append((c.gpuEndTime - c.gpuStartTime) * 1000)
    }
    func p(_ v: [Double], _ q: Double) -> String { String(format: "%.2f", v.sorted()[Int(Double(v.count - 1) * q)]) }
    print("pan frame at \(w)x\(h): CPU+GPU median \(p(wall, 0.5)) ms, p95 \(p(wall, 0.95)) ms; GPU alone median \(p(gpu, 0.5)), p95 \(p(gpu, 0.95)); CPU encode median \(p(cpu, 0.5)), p95 \(p(cpu, 0.95))")
}

// View maths
do {
    var t = ViewTransform(canvasSize: CGSize(width: 800, height: 600), pixelRatio: 2)
    let g = ViewImageGeometry(size: CGSize(width: 3000, height: 2000))
    for _ in 0..<200 {
        let p = CGPoint(x: .random(in: 0...800, using: &rng), y: .random(in: 0...600, using: &rng)), before = t.textureToNanogui(g).inverted.applying(p)
        t.scale(Float.random(in: -6...6, using: &rng), around: p)
        let after = t.textureToNanogui(g).inverted.applying(p), tolerance = 0.5 / CGFloat(min(1, t.matrix.a)) + 0.5
        check(abs(before.x - after.x) < tolerance && abs(before.y - after.y) < tolerance, "zoom moved the point under the pointer: \(before) \(after) scale \(t.matrix.a)")
        if t.matrix.a > 40 || t.matrix.a < 0.05 { t.resetTransform() }
        t.translate(dx: .random(in: -30...30, using: &rng), dy: .random(in: -30...30, using: &rng))
    }
    t.resetTransform(); t.fitImageToScreen(g)
    let a = t.textureToNanogui(g).applying(.zero), b = t.textureToNanogui(g).applying(CGPoint(x: 3000, y: 2000))
    check(abs(b.x - a.x - 800) < 0.5 && a.y > 30 && abs((a.y + b.y) / 2 - 300) < 0.5, "fit: \(a) \(b)")
}
// Both ways from the screen to the image must agree: the shader's (texture coordinates) and the one for pixel values and the mouse.
for _ in 0..<500 {
    var t = ViewTransform(canvasSize: CGSize(width: .random(in: 200...2000, using: &rng), height: .random(in: 200...1500, using: &rng)), pixelRatio: 2)
    let data = CGRect(x: Int.random(in: -50...50, using: &rng), y: Int.random(in: -50...50, using: &rng), width: Int.random(in: 10...6000, using: &rng), height: Int.random(in: 10...6000, using: &rng))
    let g = ViewImageGeometry(size: data.size, dataWindow: data, displayWindow: CGRect(x: 3, y: -7, width: 900, height: 700)), other = CGRect(x: 0, y: 0, width: 801, height: 600)
    t.scale(.random(in: -10...10, using: &rng), around: CGPoint(x: 100, y: 90)); t.translate(dx: 31, dy: -17)
    let p = CGPoint(x: .random(in: 0...t.canvasSize.width, using: &rng), y: .random(in: 0...t.canvasSize.height, using: &rng))
    let uv = t.transform(g, currentDisplayWindow: other).inverted.applying(CGPoint(x: p.x / t.canvasSize.width * 2 - 1, y: 1 - p.y / t.canvasSize.height * 2)), pixel = t.textureToNanogui(g, currentDisplayWindow: other).inverted.applying(p)
    let tolerance = 1.5 / CGFloat(min(1, t.matrix.a)) * 0.02 + CGFloat(max(data.width, data.height)) * 2e-5
    check(abs(uv.x * data.width - pixel.x) < tolerance && abs(uv.y * data.height - pixel.y) < tolerance, "texture \(uv.x * data.width),\(uv.y * data.height) but pixel \(pixel)")
}
print("shader-test \(parts.sorted().joined(separator: " ")): \(failures) failed")
exit(failures == 0 ? 0 : 1)
