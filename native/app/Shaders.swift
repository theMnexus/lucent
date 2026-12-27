import Metal
import simd

/// The UberShader port uses one packed block so vertex and fragment state are
/// captured together for a frame. Every member is a float4 to keep the Swift
/// and Metal layouts identical.
public struct PackedUniforms {
    public var pixelCheckerDither: SIMD4<Float>
    public var imageTransform: SIMD4<Float>
    public var referenceTransform: SIMD4<Float>
    public var exposureOffsetGammaMultiplier: SIMD4<Float>
    public var brightnessRolloffClipTonemap: SIMD4<Float>
    public var metricChannelHasImageHasReference: SIMD4<Float>
    public var channelMask: SIMD4<Float>
    public var cropMinMax: SIMD4<Float>
    public var background: SIMD4<Float>
    public var dither: SIMD4<Float>

    public init(
        pixelSize: SIMD2<Float> = .zero,
        checkerSize: SIMD2<Float> = SIMD2<Float>(repeating: 20),
        ditherSize: Float = 8,
        imageScale: SIMD2<Float> = .zero,
        imageOffset: SIMD2<Float> = .zero,
        referenceScale: SIMD2<Float> = .zero,
        referenceOffset: SIMD2<Float> = .zero,
        exposure: Float = 0,
        offset: Float = 0,
        gamma: Float = 2.2,
        colorMultiplier: Float = 1,
        brightnessLimit: Float = 8,
        rolloffStops: Float = 1,
        clipToLdr: Bool = false,
        tonemap: Int = 0,
        metric: Int = 0,
        channelConfig: Int = 5,
        hasImage: Bool = false,
        hasReference: Bool = false,
        channelMask: SIMD4<Float> = SIMD4<Float>(repeating: 1),
        cropMin: SIMD2<Float> = SIMD2<Float>(repeating: -.greatestFiniteMagnitude),
        cropMax: SIMD2<Float> = SIMD2<Float>(repeating: .greatestFiniteMagnitude),
        background: SIMD4<Float> = .zero
    ) {
        self.pixelCheckerDither = SIMD4(pixelSize.x, pixelSize.y, checkerSize.x, checkerSize.y)
        self.imageTransform = SIMD4(imageScale.x, imageScale.y, imageOffset.x, imageOffset.y)
        self.referenceTransform = SIMD4(referenceScale.x, referenceScale.y, referenceOffset.x, referenceOffset.y)
        self.exposureOffsetGammaMultiplier = SIMD4(exposure, offset, gamma, colorMultiplier)
        self.brightnessRolloffClipTonemap = SIMD4(brightnessLimit, rolloffStops, clipToLdr ? 1 : 0, Float(tonemap))
        self.metricChannelHasImageHasReference = SIMD4(Float(metric), Float(channelConfig), hasImage ? 1 : 0, hasReference ? 1 : 0)
        self.channelMask = channelMask
        self.cropMinMax = SIMD4(cropMin.x, cropMin.y, cropMax.x, cropMax.y)
        self.background = background
        self.dither = SIMD4(ditherSize == 0 ? 0 : 1 / 256, 0, 0, 0)
        _ = ditherSize // The old matrix is always 8 by 8. Its scale is in the matrix texels.
    }
}

public let lucentMetalShaderSource = #"""
using namespace metal;

struct PackedUniforms {
    float4 pixelCheckerDither;
    float4 imageTransform;
    float4 referenceTransform;
    float4 exposureOffsetGammaMultiplier;
    float4 brightnessRolloffClipTonemap;
    float4 metricChannelHasImageHasReference;
    float4 channelMask;
    float4 cropMinMax;
    float4 background;
    float4 dither;
};

struct VertexOut {
    float4 position [[position]];
    float2 checkerUv;
    float2 ditherUv;
    float2 imageUv;
    float2 referenceUv;
};

vertex VertexOut vertex_main(const device packed_float2* positions [[buffer(0)]],
                             const constant PackedUniforms& u [[buffer(1)]], uint id [[vertex_id]]) {
    VertexOut out;
    float2 p = positions[id];
    out.position = float4(p, 1.0f, 1.0f);
    float2 pixelSize = u.pixelCheckerDither.xy;
    float2 checkerSize = u.pixelCheckerDither.zw;
    out.checkerUv = (p / pixelSize + 0.25f) / checkerSize;
    out.ditherUv = (p / pixelSize + 0.25f) / 8.0f;
    out.imageUv = p * u.imageTransform.xy + u.imageTransform.zw;
    out.referenceUv = p * u.referenceTransform.xy + u.referenceTransform.zw;
    return out;
}

float average(float3 col) { return (col.r + col.g + col.b) / 3.0f; }
float3 applyExposureAndOffset(float3 col, float exposure, float offset) {
    return pow(2.0f, exposure) * col + offset;
}
float3 falseColor(float v, texture2d<float, access::sample> map, sampler s) {
    v = clamp(v, 0.0f, 1.0f);
    return map.sample(s, float2(v, 0.5f)).rgb;
}
float3 applyGamma(float3 col, float gamma) { return sign(col) * pow(abs(col), float3(gamma)); }

float3 applyTonemap(float3 col, float4 background, int tonemap, float offset, float gamma,
                    texture2d<float, access::sample> map, sampler mapSampler) {
    switch (tonemap) {
        case 0:
            col = col + (pow(background.rgb, float3(gamma)) - offset) * background.a;
            return applyGamma(col, 1.0f / gamma);
        case 1:
            return falseColor(log2(average(col) + 0.03125f) / 10.0f + 0.5f, map, mapSampler) +
                   (background.rgb - falseColor(0.0f, map, mapSampler)) * background.a;
        case 2:
            return float3(-average(min(col, float3(0.0f))) * 2.0f,
                          average(max(col, float3(0.0f))) * 2.0f, 0.0f) + background.rgb * background.a;
    }
    return float3(0.0f);
}

float3 applyMetric(float3 col, float3 reference, int metric) {
    switch (metric) {
        case 0: return col;
        case 1: return abs(col);
        case 2: return col * col;
        case 3: return abs(col) / (reference + float3(0.01f));
        case 4: return col * col / (reference * reference + float3(0.01f));
    }
    return float3(0.0f);
}

float4 applyMask(float4 color, float4 mask) {
    return color * mask + float4(0.0f, 0.0f, 0.0f, 1.0f) * (float4(1.0f) - mask);
}

float4 sampleImage(texture2d<float, access::sample> image, sampler s, float4 mask, float2 uv, int layout) {
    float4 color = image.sample(s, uv);
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return float4(0.0f);
    switch (layout) {
        case 0: color = float4(color.rrr, 1.0f); break;
        case 1: color = float4(color.rg, 0.0f, 1.0f); break;
        case 2: color = float4(color.rgb, 1.0f); break;
        case 3: color = float4(color.rrr, color.g); break;
        case 4: color = float4(color.rg, 0.0f, color.b); break;
        case 5: break;
    }
    return applyMask(color, mask);
}

float4 dither(float4 color, texture2d<float, access::sample> matrix, sampler s, float2 uv, float scale) {
    color.rgb += matrix.sample(s, fract(uv)).r * scale;
    return color;
}
float3 limitBrightness(float3 x, float logHi, float shoulderStops) {
    const float shoulderStart = logHi - shoulderStops;
    const float3 logx = log2(max(x, 1e-6f));
    const float3 t = (logx - shoulderStart) / shoulderStops;
    const float3 s = exp(-t);
    const float3 compressed = exp2(logHi - shoulderStops * s);
    return select(compressed, x, logx <= shoulderStart);
}
float3 smoothClamp(float3 color, float brightnessLimit, float rolloffStops, bool clipToLdr) {
    color = applyGamma(limitBrightness(applyGamma(color, 2.2f), brightnessLimit, rolloffStops), 1.0f / 2.2f);
    const float minVal = clipToLdr ? 0.0f : -64.0f;
    const float maxVal = clipToLdr ? 1.0f : 64.0f;
    return clamp(color, float3(minVal), float3(maxVal));
}

fragment float4 fragment_main(VertexOut vert [[stage_in]],
                              texture2d<float, access::sample> image [[texture(0)]], sampler imageSampler [[sampler(0)]],
                              texture2d<float, access::sample> reference [[texture(1)]], sampler referenceSampler [[sampler(1)]],
                              texture2d<float, access::sample> colormap [[texture(2)]], sampler colormapSampler [[sampler(2)]],
                              texture2d<float, access::sample> ditherMatrix [[texture(3)]], sampler ditherSampler [[sampler(3)]],
                              const constant PackedUniforms& u [[buffer(0)]]) {
    const int tonemap = int(u.brightnessRolloffClipTonemap.w);
    const int metric = int(u.metricChannelHasImageHasReference.x);
    const int channelConfig = int(u.metricChannelHasImageHasReference.y);
    const bool hasImage = u.metricChannelHasImageHasReference.z != 0.0f;
    const bool hasReference = u.metricChannelHasImageHasReference.w != 0.0f;
    const float4 mask = u.channelMask;
    const float2 cropMin = u.cropMinMax.xy;
    const float2 cropMax = u.cropMinMax.zw;
    const float4 bgColor = u.background;
    const float3 darkGray = float3(0.5f);
    const float3 lightGray = float3(0.55f);
    const float3 checker = int(floor(vert.checkerUv.x) + floor(vert.checkerUv.y)) % 2 == 0 ? darkGray : lightGray;
    const float cropAlpha = vert.imageUv.x < cropMin.x || vert.imageUv.x > cropMax.x ||
        vert.imageUv.y < cropMin.y || vert.imageUv.y > cropMax.y ? 0.3f : 1.0f;
    float4 val = float4(0.0f);
    if (hasImage) {
        val = sampleImage(image, imageSampler, mask, vert.imageUv, channelConfig);
        val.a *= cropAlpha;
    }
    if (hasReference) {
        float4 referenceVal = sampleImage(reference, referenceSampler, mask, vert.referenceUv, channelConfig);
        referenceVal.a *= cropAlpha;
        val = float4(applyMetric(val.rgb - referenceVal.rgb, referenceVal.rgb, metric), (val.a + referenceVal.a) * 0.5f);
    }
    const bool outsideImage = (!hasImage || any(vert.imageUv < 0.0f) || any(vert.imageUv > 1.0f)) &&
        (!hasReference || any(vert.referenceUv < 0.0f) || any(vert.referenceUv > 1.0f));
    if (outsideImage && bgColor.a == 0.0f) return float4(0.0f);
    val += bgColor * (1.0f - val.a);
    float4 color = float4(applyTonemap(
        u.exposureOffsetGammaMultiplier.w * applyExposureAndOffset(val.rgb,
            u.exposureOffsetGammaMultiplier.x, u.exposureOffsetGammaMultiplier.y),
        float4(checker, 1.0f - val.a), tonemap, u.exposureOffsetGammaMultiplier.y,
        u.exposureOffsetGammaMultiplier.z, colormap, colormapSampler), 1.0f);
    color.rgb = smoothClamp(color.rgb, u.brightnessRolloffClipTonemap.x,
        u.brightnessRolloffClipTonemap.y, u.brightnessRolloffClipTonemap.z != 0.0f);
    return dither(color, ditherMatrix, ditherSampler, vert.ditherUv, u.dither.x);
}
"""#

public func makeLucentLibrary(device: MTLDevice) throws -> MTLLibrary {
    try device.makeLibrary(source: lucentMetalShaderSource, options: nil)
}
