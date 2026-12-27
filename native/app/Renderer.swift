import Foundation
import Metal

public final class Renderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [UInt: MTLRenderPipelineState] = [:]
    private let imageSamplerNearest: MTLSamplerState
    private let imageSamplerLinear: MTLSamplerState
    private let imageSamplerTrilinear: MTLSamplerState
    private var mixedSamplers: [Int: MTLSamplerState] = [:]
    private let dummyImage: MTLTexture
    private let dummyColorMap: MTLTexture
    private let ditherMatrix: MTLTexture
    private let positions: [SIMD2<Float>] = [
        SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, -1), SIMD2(1, 1), SIMD2(-1, 1)
    ]

    public init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue(), let library = try? makeLucentLibrary(device: device) else {
            throw NSError(domain: "LucentRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal renderer setup failed"])
        }
        commandQueue = queue
        self.library = library
        imageSamplerNearest = try Renderer.makeSampler(device: device, min: .nearest, mag: .nearest, mip: .notMipmapped)
        imageSamplerLinear = try Renderer.makeSampler(device: device, min: .linear, mag: .linear, mip: .notMipmapped)
        imageSamplerTrilinear = try Renderer.makeSampler(device: device, min: .linear, mag: .linear, mip: .linear)
        guard let image = Renderer.makeTexture(device: device, width: 1, height: 1, format: .rgba16Float),
              let map = Renderer.makeTexture(device: device, width: 1, height: 1, format: .rgba16Float),
              let dither = Renderer.makeTexture(device: device, width: 8, height: 8, format: .r32Float) else {
            throw NSError(domain: "LucentRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal texture setup failed"])
        }
        dummyImage = image
        dummyColorMap = map
        ditherMatrix = dither
        let white = [UInt16](repeating: 0x3c00, count: 4) // 1.0 as half
        dummyImage.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: white, bytesPerRow: 8)
        dummyColorMap.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: white, bytesPerRow: 8)
        let bayer = [0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26,
                     12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
                     3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25,
                     15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21]
        let matrix = bayer.map { Float($0) / 64 - 0.5 }
        dither.replace(region: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0, withBytes: matrix, bytesPerRow: 8 * MemoryLayout<Float>.stride)
    }

    private static func makeTexture(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    private static func makeSampler(device: MTLDevice, min: MTLSamplerMinMagFilter, mag: MTLSamplerMinMagFilter,
                                    mip: MTLSamplerMipFilter) throws -> MTLSamplerState {
        let d = MTLSamplerDescriptor()
        d.minFilter = min; d.magFilter = mag; d.mipFilter = mip
        d.sAddressMode = .clampToEdge; d.tAddressMode = .clampToEdge
        d.normalizedCoordinates = true
        guard let result = device.makeSamplerState(descriptor: d) else {
            throw NSError(domain: "LucentRenderer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Metal sampler setup failed"])
        }
        return result
    }

    private func pipeline(for pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let key = pixelFormat.rawValue
        if let pipeline = pipelines[key] { return pipeline }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertex_main")
        descriptor.fragmentFunction = library.makeFunction(name: "fragment_main")
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = false
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            throw NSError(domain: "LucentRenderer", code: 4, userInfo: [NSLocalizedDescriptionKey: "Metal pipeline setup failed"])
        }
        pipelines[key] = pipeline
        return pipeline
    }

    private func sampler(minFilter: Int, magFilter: Int) -> MTLSamplerState {
        if minFilter == magFilter {
            switch minFilter {
            case 0: return imageSamplerNearest
            case 1: return imageSamplerLinear
            default: return imageSamplerTrilinear
            }
        }
        let min: MTLSamplerMinMagFilter = minFilter == 0 ? .nearest : .linear
        let mag: MTLSamplerMinMagFilter = magFilter == 0 ? .nearest : .linear
        let mip: MTLSamplerMipFilter = minFilter == 2 || magFilter == 2 ? .linear : .notMipmapped // as nanogui's Texture did
        let key = minFilter * 3 + magFilter
        if let known = mixedSamplers[key] { return known }
        let made = (try? Renderer.makeSampler(device: device, min: min, mag: mag, mip: mip)) ?? imageSamplerNearest
        mixedSamplers[key] = made
        return made
    }

    /// Encodes one canvas quad. The caller owns the command buffer and ends the encoder.
    public func encode(into encoder: MTLRenderCommandEncoder, uniforms: PackedUniforms,
                       image: LCTexture?, reference: LCTexture?, colormap: MTLTexture? = nil,
                       minFilter: Int = 2, magFilter: Int = 0,
                       pixelFormat: MTLPixelFormat = .rgba16Float) throws {
        try encode(into: encoder, uniforms: uniforms, imageTexture: image?.texture, imageLayout: image.map { Int($0.layout.rawValue) },
                   referenceTexture: reference?.texture, referenceLayout: reference.map { Int($0.layout.rawValue) },
                   colormap: colormap, minFilter: minFilter, magFilter: magFilter, pixelFormat: pixelFormat)
    }

    /// Texture-only entry point used by headless shader tests and by the canvas before an LCTexture wrapper exists.
    public func encode(into encoder: MTLRenderCommandEncoder, uniforms: PackedUniforms,
                       imageTexture: MTLTexture?, imageLayout: Int? = nil,
                       referenceTexture: MTLTexture? = nil, referenceLayout: Int? = nil,
                       colormap: MTLTexture? = nil, minFilter: Int = 2, magFilter: Int = 0,
                       pixelFormat: MTLPixelFormat = .rgba16Float) throws {
        encoder.setRenderPipelineState(try pipeline(for: pixelFormat))
        encoder.setVertexBytes(positions, length: positions.count * MemoryLayout<SIMD2<Float>>.stride, index: 0)
        encoder.setVertexBytes([uniforms], length: MemoryLayout<PackedUniforms>.stride, index: 1)
        var u = uniforms
        u.metricChannelHasImageHasReference.z = imageTexture == nil ? 0 : 1
        u.metricChannelHasImageHasReference.w = referenceTexture == nil ? 0 : 1
        u.metricChannelHasImageHasReference.y = Float(imageLayout ?? Int(u.metricChannelHasImageHasReference.y))
        u.dither.x = pixelFormat == .bgra8Unorm ? 1.0 / 256.0 : 0
        encoder.setFragmentBytes([u], length: MemoryLayout<PackedUniforms>.stride, index: 0)
        encoder.setFragmentTexture(imageTexture ?? dummyImage, index: 0)
        encoder.setFragmentTexture(referenceTexture ?? dummyImage, index: 1)
        encoder.setFragmentTexture(colormap ?? dummyColorMap, index: 2)
        encoder.setFragmentTexture(ditherMatrix, index: 3)
        let imageSampler = sampler(minFilter: minFilter, magFilter: magFilter)
        let referenceSampler = sampler(minFilter: minFilter, magFilter: magFilter)
        encoder.setFragmentSamplerState(imageSampler, index: 0)
        encoder.setFragmentSamplerState(referenceSampler, index: 1)
        encoder.setFragmentSamplerState(imageSamplerLinear, index: 2)
        encoder.setFragmentSamplerState(imageSamplerNearest, index: 3)
        _ = referenceLayout
    }

    public func render(to texture: MTLTexture, uniforms: PackedUniforms,
                       image: MTLTexture? = nil, imageLayout: Int? = nil,
                       reference: MTLTexture? = nil, referenceLayout: Int? = nil,
                       colormap: MTLTexture? = nil, minFilter: Int = 2, magFilter: Int = 0) throws -> MTLCommandBuffer {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw NSError(domain: "LucentRenderer", code: 5, userInfo: [NSLocalizedDescriptionKey: "Metal command buffer setup failed"])
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw NSError(domain: "LucentRenderer", code: 6, userInfo: [NSLocalizedDescriptionKey: "Metal encoder setup failed"])
        }
        try encode(into: encoder, uniforms: uniforms, imageTexture: image, imageLayout: imageLayout,
                   referenceTexture: reference, referenceLayout: referenceLayout, colormap: colormap,
                   minFilter: minFilter, magFilter: magFilter, pixelFormat: texture.pixelFormat)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        return commandBuffer
    }
}
