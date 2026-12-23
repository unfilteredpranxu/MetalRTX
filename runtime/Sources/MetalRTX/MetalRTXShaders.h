#ifndef METALRTX_SHADERS_H
#define METALRTX_SHADERS_H

// Embedded Metal Shading Language (MSL) post-processing pipeline for MetalRTX v0.3.
// Compiled once on-device via newLibraryWithSource: and cached in MTLBinaryArchive.
// Strictly TBDR-friendly: full-screen triangle, zero ShaderWrite compute barriers,
// all working textures are Private (RenderTarget | ShaderRead only).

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

static inline float3 acesFilmic(float3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

static inline float3 applyVibrance(float3 color, float amount) {
    float luma = luminance(color);
    float maxC = max(color.r, max(color.g, color.b));
    float minC = min(color.r, min(color.g, color.b));
    float sat = maxC - minC;
    float boost = amount * (1.0 - sat);
    return max(mix(float3(luma), color, 1.0 + boost), 0.0);
}

static inline float3 softThreshold(float3 c, float threshold, float knee) {
    float br = max(c.r, max(c.g, c.b));
    float soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / max(4.0 * knee, 1e-5);
    float contrib = max(soft, br - threshold) / max(br, 1e-5);
    return c * contrib;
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

    // Keep sky glow delicate except very bright sun/cloud highlights.
    float threshold = isSky ? 0.80 : 0.62;
    float knee = isSky ? 0.18 : 0.30;
    float3 bright = softThreshold(c, threshold, knee);
    if (isSky) {
        bright *= 0.65;
    }

    // Clamp extreme fireflies for temporal stability.
    bright = min(bright, float3(4.0));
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

// Final composite: Atmospheric fog + bloom + ACES filmic + exposure + vibrance +
// subtle depth-aware sharpening & vignette.
fragment float4 mrtx_composite_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex [[texture(1)]],
    texture2d<float> bloomTex [[texture(2)]],
    sampler samp [[sampler(0)]],
    sampler depthSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float3 src = srgbToLinear(colorTex.sample(samp, in.uv).rgb);
    float rawDepth = depthTex.sample(depthSamp, in.uv);
    float normDepth = normalizeDepth(rawDepth, u.isDepthReversed);
    bool isSky = (normDepth >= 0.999995);

    // Subtle edge-safe CAS-lite sharpening on geometry only.
    if (u.vignetteSharpen > 0.5 && !isSky) {
        float2 t = u.texelSize;
        float3 n = srgbToLinear(colorTex.sample(samp, in.uv + float2( 0.0, -t.y)).rgb);
        float3 s = srgbToLinear(colorTex.sample(samp, in.uv + float2( 0.0,  t.y)).rgb);
        float3 e = srgbToLinear(colorTex.sample(samp, in.uv + float2( t.x,  0.0)).rgb);
        float3 w = srgbToLinear(colorTex.sample(samp, in.uv + float2(-t.x,  0.0)).rgb);
        float3 avg = (n + s + e + w) * 0.25;
        float3 minN = min(src, min(min(n, s), min(e, w)));
        float3 maxN = max(src, max(max(n, s), max(e, w)));
        float3 sharp = src + (src - avg) * 0.28;
        src = clamp(sharp, minN, maxN);
    }

    // Atmospheric distance fog with warm-horizon / cool-sky tint derived from frame sky tone.
    if (u.fogIntensity > 0.001) {
        float viewDist = linearizeDepth(normDepth, u.nearPlane, u.farPlane);
        float horizonSampleY = clamp(in.uv.y, 0.05, 0.55);
        float3 skyTop = float3(0.32, 0.56, 0.92);
        float3 skyHorizon = float3(0.76, 0.85, 0.98);
        // Adapt fog brightness gently to current scene luma so caves/night stay dark & moody.
        float3 horizonProbe = srgbToLinear(colorTex.sample(samp, float2(0.5, horizonSampleY * 0.35)).rgb);
        float sceneLight = clamp(luminance(horizonProbe) * 1.45, 0.04, 1.15);
        float heightFade = smoothstep(0.0, 0.85, in.uv.y);
        float3 fogColor = mix(skyTop, skyHorizon, 0.55 + 0.45 * heightFade) * sceneLight;

        if (!isSky) {
            float dNorm = max(viewDist - 12.0, 0.0);
            float fogFactor = 1.0 - exp(-pow(dNorm * 0.0078, 1.28) * u.fogIntensity);
            fogFactor = clamp(fogFactor, 0.0, 0.82);
            src = mix(src, fogColor, fogFactor);
        } else {
            // Very subtle luminous horizon band in sky without hiding stars/moon.
            float band = exp(-pow(abs(in.uv.y - 0.52) * 5.0, 2.0));
            src += fogColor * (band * 0.045 * u.fogIntensity);
        }
    }

    // Soft bloom glow.
    if (u.bloomIntensity > 0.001) {
        float3 bloom = bloomTex.sample(samp, in.uv).rgb;
        src += bloom * (u.bloomIntensity * 0.55);
    }

    // Exposure + ACES filmic tonemap (matched slightly bright so default ~1.05 looks natural).
    float3 mapped = acesFilmic(src * (u.exposure * 1.18));

    // Gentle midtone contrast curve.
    mapped = clamp((mapped - 0.5) * 1.05 + 0.5, 0.0, 1.0);

    // Vibrance boost (lifts muted foliage/water/stone without clipping neon pixels).
    if (u.vibrance > 0.001) {
        mapped = clamp(applyVibrance(mapped, u.vibrance), 0.0, 1.0);
    }

    // Subtle cinematic vignette.
    if (u.vignetteSharpen > 0.5) {
        float2 centered = in.uv * 2.0 - 1.0;
        float distSq = dot(centered, centered);
        float vig = 1.0 - smoothstep(0.55, 1.95, distSq) * 0.16;
        mapped *= vig;
    }

    float3 outColor = (u.encodeSRGB > 0.5) ? linearToSrgb(mapped) : mapped;
    return float4(outColor, 1.0);
}
)MSL";

} // namespace metalrtx

#endif /* METALRTX_SHADERS_H */
