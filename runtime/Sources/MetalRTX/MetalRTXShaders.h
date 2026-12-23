#ifndef METALRTX_SHADERS_H
#define METALRTX_SHADERS_H

// Embedded Metal Shading Language (MSL) post-processing pipeline for MetalRTX v0.3.1.
// Compiled once on-device via newLibraryWithSource: and cached in MTLBinaryArchive.
// Strictly TBDR-friendly: full-screen triangle, zero ShaderWrite compute barriers,
// zero raw blit-to-drawable, all working textures are Private (RenderTarget | ShaderRead).

namespace metalrtx {

struct PostProcessUniforms {
    float texelSizeX;
    float texelSizeY;
    float bloomIntensity;
    float fogIntensity;
    float exposure;
    float vibrance;
    float isDepthReversed;
    float encodeSRGB;
    float vignetteSharpen;
    float nearPlane;
    float farPlane;
    float timeSec;
};
static_assert(sizeof(PostProcessUniforms) == 48, "PostProcessUniforms must stay 48 bytes");

static const char *const kPostProcessMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct PostProcessUniforms {
    float2 texelSize;
    float bloomIntensity;
    float fogIntensity;
    float exposure;
    float vibrance;
    float isDepthReversed;
    float encodeSRGB;
    float vignetteSharpen;
    float nearPlane;
    float farPlane;
    float timeSec;
};

struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenOut mrtx_fullscreen_vs(uint vid [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    FullscreenOut out;
    float2 p = positions[vid];
    out.position = float4(p, 0.0, 1.0);
    // Flip Y for Metal texture coordinates (top-left origin).
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

// Accurate piecewise sRGB <-> Linear conversions (applied ONCE at input and ONCE at output).
static inline float3 srgbToLinear(float3 c) {
    c = max(c, 0.0);
    float3 lo = c / 12.92;
    float3 hi = pow((c + 0.055) / 1.055, float3(2.4));
    return select(hi, lo, c <= 0.04045);
}

static inline float3 linearToSrgb(float3 c) {
    c = clamp(c, 0.0, 1.0);
    float3 lo = c * 12.92;
    float3 hi = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
    return select(hi, lo, c <= 0.0031308);
}

static inline float luminance(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

static inline float normalizeDepth(float rawDepth, float isReversed) {
    return (isReversed > 0.5) ? (1.0 - rawDepth) : rawDepth;
}

static inline float linearizeDepth(float normDepth, float nearP, float farP) {
    float denom = max(farP - normDepth * (farP - nearP), 1e-4);
    return (nearP * farP) / denom;
}

// Soft shadow-preserving filmic tonemapper (AgX-like highlight roll-off, neutral toe).
// Preserves shadow detail in dark dirt/tree foliage without crushing blacks or clipping reds.
static inline float3 softFilmicTonemap(float3 x) {
    x = max(x, 0.0);
    const float knee = 0.72;
    const float headroom = 1.0 - knee;
    float3 excess = max(x - knee, 0.0);
    // Exact C1 identity for [0..knee], smooth asymptotic highlight roll-off above knee.
    float3 rolled = knee + headroom * (excess / (excess + headroom));
    float3 mapped = select(rolled, x, x <= knee);

    // Subtle AgX-inspired highlight desaturation prevents neon grass and red clipping.
    float peak = max(mapped.r, max(mapped.g, mapped.b));
    float desat = smoothstep(0.68, 1.02, peak) * 0.16;
    float luma = luminance(mapped);
    mapped = mix(mapped, float3(luma), desat);
    return clamp(mapped, 0.0, 1.0);
}

// Gentle luma-preserving vibrance in linear space (protects already-saturated browns/reds/greens).
static inline float3 applyVibranceLinear(float3 color, float amount) {
    float luma = max(luminance(color), 1e-5);
    float maxC = max(color.r, max(color.g, color.b));
    float minC = min(color.r, min(color.g, color.b));
    float sat = clamp((maxC - minC) / max(maxC, 1e-4), 0.0, 1.0);
    // Attenuate boost in very dark shadows so dirt/bark never shifts toward blood-red.
    float shadowGuard = smoothstep(0.02, 0.18, luma);
    float boost = amount * (1.0 - sat * sat) * shadowGuard;
    return max(mix(float3(luma), color, 1.0 + boost), 0.0);
}

static inline float3 softThreshold(float3 c, float threshold, float knee) {
    float br = max(c.r, max(c.g, c.b));
    float soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / max(4.0 * knee, 1e-5);
    float contrib = max(soft, br - threshold) / max(br, 1e-5);
    return c * contrib;
}

// Lightweight AMD-CAS-style 5-tap adaptive sharpening & upscale reconstruction in linear space.
static inline float3 sampleColorCAS(
    texture2d<float> colorTex,
    sampler samp,
    float2 uv,
    float2 texelSize,
    float strength
) {
    float3 c = srgbToLinear(colorTex.sample(samp, uv).rgb);
    if (strength <= 0.001) {
        return c;
    }
    float3 n = srgbToLinear(colorTex.sample(samp, uv + float2( 0.0, -texelSize.y)).rgb);
    float3 s = srgbToLinear(colorTex.sample(samp, uv + float2( 0.0,  texelSize.y)).rgb);
    float3 e = srgbToLinear(colorTex.sample(samp, uv + float2( texelSize.x,  0.0)).rgb);
    float3 w = srgbToLinear(colorTex.sample(samp, uv + float2(-texelSize.x,  0.0)).rgb);

    float3 minRGB = min(c, min(min(n, s), min(e, w)));
    float3 maxRGB = max(c, max(max(n, s), max(e, w)));
    float3 amp = clamp(min(minRGB, 1.0 - maxRGB) / max(maxRGB, 1e-4), 0.0, 1.0);
    amp = sqrt(amp);
    float3 wRGB = amp * (-0.125 * strength);
    float3 out = (c + (n + s + e + w) * wRGB) / max(1.0 + 4.0 * wRGB, float3(1e-4));
    return clamp(out, minRGB, maxRGB);
}

// Simple upright fullscreen copy pass (used after optional MTLFXSpatialScaler -> drawable).
// Replaces raw MTLBlitCommandEncoder copyFromTexture which triggered 90-degree rotation
// and tile corruption on iPadOS 27.4 Beta CAMetalDrawable.
fragment float4 mrtx_copy_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    sampler samp [[sampler(0)]]
) {
    return float4(srcTex.sample(samp, in.uv).rgb, 1.0);
}

// Pass 1: Extract bright HDR highlights (emissives, lava, torches, sun, clouds)
// into half-res RGBA16Float target with gentle sky attenuation so daylight stays crisp.
fragment float4 mrtx_bloom_extract_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex [[texture(1)]],
    sampler samp [[sampler(0)]],
    sampler depthSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float2 o = u.texelSize * 0.5;
    float3 c0 = srgbToLinear(colorTex.sample(samp, in.uv + float2(-o.x, -o.y)).rgb);
    float3 c1 = srgbToLinear(colorTex.sample(samp, in.uv + float2( o.x, -o.y)).rgb);
    float3 c2 = srgbToLinear(colorTex.sample(samp, in.uv + float2(-o.x,  o.y)).rgb);
    float3 c3 = srgbToLinear(colorTex.sample(samp, in.uv + float2( o.x,  o.y)).rgb);
    float3 c = (c0 + c1 + c2 + c3) * 0.25;

    float d = normalizeDepth(depthTex.sample(depthSamp, in.uv), u.isDepthReversed);
    bool isSky = (d >= 0.999995);

    float threshold = isSky ? 0.84 : 0.68;
    float knee = isSky ? 0.16 : 0.26;
    float3 bright = softThreshold(c, threshold, knee);
    if (isSky) {
        bright *= 0.55;
    }

    bright = min(bright, float3(3.0));
    return float4(bright, 1.0);
}

// Pass 2/3: Dual-Kawase 5-tap downsample (texelSize = source texel size).
fragment float4 mrtx_kawase_down_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    sampler samp [[sampler(0)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float2 hp = u.texelSize * 1.5;
    float3 sum = srcTex.sample(samp, in.uv).rgb * 4.0;
    sum += srcTex.sample(samp, in.uv + float2(-hp.x, -hp.y)).rgb;
    sum += srcTex.sample(samp, in.uv + float2( hp.x, -hp.y)).rgb;
    sum += srcTex.sample(samp, in.uv + float2(-hp.x,  hp.y)).rgb;
    sum += srcTex.sample(samp, in.uv + float2( hp.x,  hp.y)).rgb;
    return float4(sum * (1.0 / 8.0), 1.0);
}

// Pass 4/5: Dual-Kawase 8-tap tent upsample (texelSize = source texel size).
fragment float4 mrtx_kawase_up_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    sampler samp [[sampler(0)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float2 hp = u.texelSize * 1.25;
    float3 sum = float3(0.0);
    sum += srcTex.sample(samp, in.uv + float2(-hp.x * 2.0, 0.0)).rgb;
    sum += srcTex.sample(samp, in.uv + float2(-hp.x,  hp.y)).rgb * 2.0;
    sum += srcTex.sample(samp, in.uv + float2( 0.0,  hp.y * 2.0)).rgb;
    sum += srcTex.sample(samp, in.uv + float2( hp.x,  hp.y)).rgb * 2.0;
    sum += srcTex.sample(samp, in.uv + float2( hp.x * 2.0, 0.0)).rgb;
    sum += srcTex.sample(samp, in.uv + float2( hp.x, -hp.y)).rgb * 2.0;
    sum += srcTex.sample(samp, in.uv + float2( 0.0, -hp.y * 2.0)).rgb;
    sum += srcTex.sample(samp, in.uv + float2(-hp.x, -hp.y)).rgb * 2.0;
    return float4(sum * (1.0 / 12.0), 1.0);
}

// Final composite: bilinear + CAS upscale/sharpen (linear) + atmospheric fog +
// soft bloom + exposure + shadow-preserving filmic tonemap + gentle vibrance +
// subtle vignette + single linear->sRGB encode.
fragment float4 mrtx_composite_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex [[texture(1)]],
    texture2d<float> bloomTex [[texture(2)]],
    sampler samp [[sampler(0)]],
    sampler depthSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float rawDepth = depthTex.sample(depthSamp, in.uv);
    float normDepth = normalizeDepth(rawDepth, u.isDepthReversed);
    bool isSky = (normDepth >= 0.999995);

    // 1. Sample worldColor once in Linear space (with optional CAS adaptive sharpening).
    float casStrength = (u.vignetteSharpen > 0.5 && !isSky) ? 0.65 : 0.0;
    float3 src = sampleColorCAS(colorTex, samp, in.uv, u.texelSize, casStrength);

    // 2. Atmospheric distance fog blended toward natural upper-center sky tone in linear space.
    if (u.fogIntensity > 0.001) {
        float viewDist = linearizeDepth(normDepth, u.nearPlane, u.farPlane);
        float3 skyProbeTop = srgbToLinear(colorTex.sample(samp, float2(0.5, 0.14)).rgb);
        float3 skyProbeMid = srgbToLinear(colorTex.sample(samp, float2(0.5, 0.24)).rgb);
        float3 sampledSky = mix(skyProbeTop, skyProbeMid, 0.5);
        float sceneLuma = clamp(luminance(sampledSky), 0.03, 0.95);
        float3 softSkyTint = float3(0.58, 0.74, 0.95) * (sceneLuma * 1.15);
        float3 fogColor = mix(softSkyTint, sampledSky, 0.55);

        if (!isSky) {
            // Keep nearby terrain (< ~12 blocks) crisp.
            float dNorm = max(viewDist - 12.0, 0.0);
            float fogFactor = 1.0 - exp(-pow(dNorm * 0.0072, 1.25) * u.fogIntensity);
            fogFactor = clamp(fogFactor, 0.0, 0.72);
            src = mix(src, fogColor, fogFactor);
        } else {
            float band = exp(-pow(abs(in.uv.y - 0.52) * 5.0, 2.0));
            src += fogColor * (band * 0.03 * u.fogIntensity);
        }
    }

    // 3. Soft bloom addition (already linear RGBA16Float).
    if (u.bloomIntensity > 0.001) {
        float3 bloom = bloomTex.sample(samp, in.uv).rgb;
        src += bloom * (u.bloomIntensity * 0.45);
    }

    // 4. Exposure + soft shadow-preserving filmic tonemap (NO linear black-crush contrast subtraction).
    float3 mapped = softFilmicTonemap(src * u.exposure);

    // 5. Gentle luma-preserving vibrance in linear space (keeps browns natural, avoids neon green).
    if (u.vibrance > 0.001) {
        mapped = clamp(applyVibranceLinear(mapped, u.vibrance), 0.0, 1.0);
    }

    // 6. Very soft cinematic vignette.
    if (u.vignetteSharpen > 0.5) {
        float2 centered = in.uv * 2.0 - 1.0;
        float distSq = dot(centered, centered);
        float vig = 1.0 - smoothstep(0.65, 2.10, distSq) * 0.11;
        mapped *= vig;
    }

    // 7. Single Linear -> sRGB encode at output.
    float3 outColor = (u.encodeSRGB > 0.5) ? linearToSrgb(mapped) : mapped;
    return float4(outColor, 1.0);
}
)MSL";

} // namespace metalrtx

#endif /* METALRTX_SHADERS_H */
