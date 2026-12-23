#ifndef METALRTX_SHADERS_H
#define METALRTX_SHADERS_H

#include <cstdint>

// Embedded Metal Shading Language (MSL) pipelines for MetalRTX v0.5.4.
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

// Standard native uniform contract passed to every .mclpack pass at [[buffer(0)]].
struct MRTXFrameUniforms {
    float resolution[2];        // offset 0
    float invResolution[2];     // offset 8
    float renderScale;          // offset 16
    float frameTimeCounter;     // offset 20
    uint32_t frameIndex;        // offset 24
    float nearPlane;            // offset 28
    float farPlane;             // offset 32
    float isReversedZ;          // offset 36
    float _pad0[2];             // offset 40 (16B alignment for float4)
    float skyColor[4];          // offset 48
    float fogColor[4];          // offset 64
    float viewProj[16];         // offset 80
    float invViewProj[16];      // offset 144
    float cameraPosition[4];    // offset 208
    float sunDirection[4];      // offset 224
    float customParams[32];     // offset 240 (128 bytes)
};
static_assert(sizeof(MRTXFrameUniforms) == 368, "MRTXFrameUniforms must stay 368 bytes");

// Extended live lighting, weather, and camera matrix block bound at [[buffer(1)]]
// for MetalRTX v0.5.4 shaders (leaves [[buffer(0)]] 368-byte ABI untouched).
struct MRTXExtendedUniforms {
    float gbufferProjection[16];
    float gbufferProjectionInverse[16];
    float gbufferModelView[16];
    float gbufferModelViewInverse[16];
    float gbufferPreviousProjection[16];
    float gbufferPreviousModelView[16];
    float cameraPosition[4];
    float previousCameraPosition[4];
    float sunPosition[4];
    float moonPosition[4];
    float shadowLightPosition[4];
    float upPosition[4];
    float skyColor[4];
    float fogColor[4];
    float eyeBrightness[2];
    float eyeBrightnessSmooth[2];
    float viewWidth;
    float viewHeight;
    float aspectRatio;
    float nearPlane;
    float farPlane;
    float worldTime;
    float sunAngle;
    float rainStrength;
    float wetness;
    float thunderStrength;
    float isEyeInWater;
    float nightVision;
    float blindness;
    float frameTimeCounter;
    float frameTime;
    uint32_t frameCounter;
};
static_assert(sizeof(MRTXExtendedUniforms) == 592, "MRTXExtendedUniforms must stay 592 bytes");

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

static inline float3 reconstructViewPos(float2 uv, float rawDepth, float isReversed, float nearP, float farP, float2 texelSize) {
    float nd = normalizeDepth(rawDepth, isReversed);
    float z = linearizeDepth(nd, nearP, farP);
    float aspect = max(texelSize.y, 1e-6) / max(texelSize.x, 1e-6);
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    const float tanHalfFov = 0.7002075; // ~70 deg vertical FOV
    return float3(ndc.x * tanHalfFov * aspect * z, ndc.y * tanHalfFov * z, z);
}

// Soft shadow-preserving filmic tonemapper (AgX-like highlight roll-off, neutral toe).
static inline float3 softFilmicTonemap(float3 x) {
    x = max(x, 0.0);
    const float knee = 0.72;
    const float headroom = 1.0 - knee;
    float3 excess = max(x - knee, 0.0);
    float3 rolled = knee + headroom * (excess / (excess + headroom));
    float3 mapped = select(rolled, x, x <= knee);

    float peak = max(mapped.r, max(mapped.g, mapped.b));
    float desat = smoothstep(0.68, 1.02, peak) * 0.16;
    float luma = luminance(mapped);
    mapped = mix(mapped, float3(luma), desat);
    return clamp(mapped, 0.0, 1.0);
}

static inline float3 applyVibranceLinear(float3 color, float amount) {
    float luma = max(luminance(color), 1e-5);
    float maxC = max(color.r, max(color.g, color.b));
    float minC = min(color.r, min(color.g, color.b));
    float sat = clamp((maxC - minC) / max(maxC, 1e-4), 0.0, 1.0);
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

// NaN/Inf-safe final color clamp (prevents single bad pixel from blooming into black/white artifacts).
static inline float3 safeFinalRGB(float3 c) {
    float r = isfinite(c.r) ? c.r : 0.0;
    float g = isfinite(c.g) ? c.g : 0.0;
    float b = isfinite(c.b) ? c.b : 0.0;
    return clamp(float3(r, g, b), 0.0, 1.0);
}

// Fullscreen copy / final presentation pass with NaN/Inf guard clamp.
// When u.fogIntensity > 0.5, applies global Pack Exposure (u.exposure) and optional
// HDR shoulder rolloff (u.vignetteSharpen > 0.5) ONLY when peak > 1.0 so LDR [0..1]
// scenes keep full crisp contrast while extreme HDR values never turn flat gray.
// All raw copies (native_metal, MetalFX intermediates, colortex seeding) keep fogIntensity == 0.
fragment float4 mrtx_copy_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    sampler samp [[sampler(0)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float3 c = srcTex.sample(samp, in.uv).rgb;
    c = float3(
        isfinite(c.r) ? max(c.r, 0.0) : 0.0,
        isfinite(c.g) ? max(c.g, 0.0) : 0.0,
        isfinite(c.b) ? max(c.b, 0.0) : 0.0
    );
    if (u.fogIntensity > 0.5) {
        c *= max(u.exposure, 0.005);
        if (u.vignetteSharpen > 0.5) {
            float peak = max(c.r, max(c.g, c.b));
            if (peak > 20.0) {
                // Extreme HDR (e.g. SEUS-v11 10,802x): compress via smooth log/ACES rolloff
                // so bright daylight retains color & contrast instead of clipping flat white.
                c = log2(1.0 + c) / max(log2(1.0 + peak), 1.0);
                c = pow(clamp(c, 0.0, 1.0), float3(1.0 / 1.4));
            } else if (peak > 1.0) {
                // Smooth ACES-style HDR shoulder compression (leaves LDR [0..1] untouched).
                c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
            }
        }
    }
    return float4(safeFinalRGB(c), 1.0);
}

// 1-frame GPU diagnostic pixel probe kernel (reads center + 4 quadrants into a Shared buffer).
// Uses access::read (zero sampler needed, works on BGRA8Unorm, RGBA16Float, R32Float).
kernel void mrtx_probe_cs(
    texture2d<float, access::read> srcTex [[texture(0)]],
    device float4 *outSamples [[buffer(0)]],
    constant uint &baseIndex [[buffer(1)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    uint w = max(srcTex.get_width(), 1u);
    uint h = max(srcTex.get_height(), 1u);
    const float2 uvs[5] = {
        float2(0.50, 0.50),
        float2(0.25, 0.25),
        float2(0.75, 0.25),
        float2(0.25, 0.75),
        float2(0.75, 0.75)
    };
    uint offset = baseIndex * 5u;
    for (uint i = 0u; i < 5u; ++i) {
        uint2 coord = uint2(
            clamp(uint(uvs[i].x * float(w)), 0u, w - 1u),
            clamp(uint(uvs[i].y * float(h)), 0u, h - 1u)
        );
        outSamples[offset + i] = srcTex.read(coord);
    }
}

struct SynthGBufferOut {
    float4 colortex0 [[color(0)]]; // sanitized live scene color (NaN/Inf clamped, alpha = 1.0)
    float4 colortex1 [[color(1)]]; // gdepth: (linearDepthNorm, emissiveMask, skyMask, daylightAO = 1.0)
    float4 colortex2 [[color(2)]]; // gnormal: unit-length view-space normal * 0.5 + 0.5 (alpha = 1.0)
};

// Built-in synthetic G-buffer pre-pass for converted Java packs reading colortex1/colortex2/colortex3.
// Guarantees smooth, unit-length, NaN-free normals so shaders never evaluate normalize(vec3(0.0)).
fragment SynthGBufferOut mrtx_synth_gbuffer_frag(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex0 [[texture(1)]],
    texture2d<float> depthTex1 [[texture(2)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float2 t = max(u.texelSize, float2(1e-5));
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    float3 rawCol = colorTex.sample(linSamp, uvC).rgb;
    float3 cleanCol = float3(
        isfinite(rawCol.r) ? clamp(rawCol.r, 0.0, 4.0) : 0.0,
        isfinite(rawCol.g) ? clamp(rawCol.g, 0.0, 4.0) : 0.0,
        isfinite(rawCol.b) ? clamp(rawCol.b, 0.0, 4.0) : 0.0
    );

    float dC = depthTex0.sample(nearSamp, uvC);
    float dL = depthTex0.sample(nearSamp, clamp(uvC + float2(-t.x, 0.0), 0.0, 1.0));
    float dR = depthTex0.sample(nearSamp, clamp(uvC + float2( t.x, 0.0), 0.0, 1.0));
    float dU = depthTex0.sample(nearSamp, clamp(uvC + float2(0.0, -t.y), 0.0, 1.0));
    float dD = depthTex0.sample(nearSamp, clamp(uvC + float2(0.0,  t.y), 0.0, 1.0));

    float nC = clamp(normalizeDepth(dC, u.isDepthReversed), 0.0, 1.0);
    float nOpaque = clamp(normalizeDepth(depthTex1.sample(nearSamp, uvC).r, u.isDepthReversed), 0.0, 1.0);
    bool isSky = (nC >= 0.999995);

    float zC = linearizeDepth(nC, u.nearPlane, u.farPlane);
    float zOpaque = linearizeDepth(nOpaque, u.nearPlane, u.farPlane);
    float linearNorm = isSky ? 1.0 : clamp(zC / max(u.farPlane, 1.0), 0.0, 1.0);

    // Emissive / bright-source mask (torches, lava, glowstone, lanterns).
    float3 linCol = srgbToLinear(cleanCol);
    float lum = luminance(linCol);
    float warmth = clamp((linCol.r - linCol.b) * 1.4, 0.0, 1.0);
    float emissive = isSky ? 0.0 : clamp(smoothstep(0.62, 1.15, lum) * (0.45 + 0.55 * warmth), 0.0, 1.0);
    float skyMask = isSky ? 1.0 : 0.0;
    (void)nOpaque;
    (void)zOpaque;

    // 4-tap closer-derivative view-space normal with strict zero-length NaN guard.
    float3 pC = reconstructViewPos(uvC, dC, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pL = reconstructViewPos(clamp(uvC + float2(-t.x, 0.0), 0.0, 1.0), dL, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pR = reconstructViewPos(clamp(uvC + float2( t.x, 0.0), 0.0, 1.0), dR, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pU = reconstructViewPos(clamp(uvC + float2(0.0, -t.y), 0.0, 1.0), dU, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pD = reconstructViewPos(clamp(uvC + float2(0.0,  t.y), 0.0, 1.0), dD, u.isDepthReversed, u.nearPlane, u.farPlane, t);

    float3 dX = (abs(pR.z - pC.z) < abs(pC.z - pL.z)) ? (pR - pC) : (pC - pL);
    float3 dY = (abs(pD.z - pC.z) < abs(pC.z - pU.z)) ? (pD - pC) : (pC - pU);
    float3 rawN = cross(dX, dY);
    float lenSq = dot(rawN, rawN);
    float3 safeN = (isSky || !isfinite(lenSq) || lenSq <= 1e-8)
        ? float3(0.0, 0.0, -1.0)
        : (rawN * rsqrt(lenSq));

    SynthGBufferOut out;
    out.colortex0 = float4(cleanCol, 1.0);
    // .w = 1.0 provides a valid non-zero daylight/AO baseline so Java deferred lighting never multiplies albedo by 0.0.
    out.colortex1 = float4(linearNorm, emissive, skyMask, 1.0);
    out.colortex2 = float4(safeN * 0.5 + 0.5, 1.0);
    return out;
}

// Pre-water opaque depth snapshot pass: worldDepth (Depth32Float_Stencil8) -> opaqueDepthTex (R32Float).
fragment float4 mrtx_depth_copy_fs(
    FullscreenOut in [[stage_in]],
    depth2d<float> depthTex [[texture(0)]],
    sampler depthSamp [[sampler(1)]]
) {
    float d = depthTex.sample(depthSamp, in.uv);
    return float4(d, d, d, 1.0);
}

// colortex1 generator: .xyz = view-space normal reconstructed from worldDepth,
// .w = water/transparent mask (1.0 where depthtex0 differs from pre-water depthtex1).
fragment float4 mrtx_gbuf_normal_water_fs(
    FullscreenOut in [[stage_in]],
    depth2d<float> depthTex0 [[texture(0)]],
    texture2d<float> depthTex1 [[texture(1)]],
    sampler depthSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    float2 t = u.texelSize;
    float dC = depthTex0.sample(depthSamp, in.uv);
    float dL = depthTex0.sample(depthSamp, in.uv + float2(-t.x, 0.0));
    float dR = depthTex0.sample(depthSamp, in.uv + float2( t.x, 0.0));
    float dU = depthTex0.sample(depthSamp, in.uv + float2(0.0, -t.y));
    float dD = depthTex0.sample(depthSamp, in.uv + float2(0.0,  t.y));

    float nC = normalizeDepth(dC, u.isDepthReversed);
    float nOpaque = normalizeDepth(depthTex1.sample(depthSamp, in.uv).r, u.isDepthReversed);
    bool isSky = (nC >= 0.999995);

    float3 pC = reconstructViewPos(in.uv, dC, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pL = reconstructViewPos(in.uv + float2(-t.x, 0.0), dL, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pR = reconstructViewPos(in.uv + float2( t.x, 0.0), dR, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pU = reconstructViewPos(in.uv + float2(0.0, -t.y), dU, u.isDepthReversed, u.nearPlane, u.farPlane, t);
    float3 pD = reconstructViewPos(in.uv + float2(0.0,  t.y), dD, u.isDepthReversed, u.nearPlane, u.farPlane, t);

    // Choose the neighbor side with the smaller depth discontinuity to keep block edges razor-sharp.
    float3 dX = (abs(pR.z - pC.z) < abs(pC.z - pL.z)) ? (pR - pC) : (pC - pL);
    float3 dY = (abs(pD.z - pC.z) < abs(pC.z - pU.z)) ? (pD - pC) : (pC - pU);
    // Right-handed view space (+X right, +Y up, +Z away from camera):
    // cross(dX, dY) yields upward normals on ground (+Y) and camera-facing normals on walls (-Z).
    float3 normal = isSky ? float3(0.0, 0.0, -1.0) : normalize(cross(dX, dY));

    // Transparent/water mask using linear depth gap (standard-Z near = 0.025).
    float zC = linearizeDepth(nC, u.nearPlane, u.farPlane);
    float zOpaque = linearizeDepth(nOpaque, u.nearPlane, u.farPlane);
    float waterMask = (!isSky && nOpaque > nC && (zOpaque - zC) > 0.04) ? 1.0 : 0.0;
    return float4(normal, waterMask);
}

// Pass 1: Extract bright HDR highlights (emissives, lava, torches, sun, clouds).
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

// Pass 2/3: Dual-Kawase 5-tap downsample.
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

// Pass 4/5: Dual-Kawase 8-tap tent upsample.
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

// Built-in final composite (CAS upscale/sharpen + fog + bloom + filmic + vibrance + vignette).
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

    float casStrength = (u.vignetteSharpen > 0.5 && !isSky) ? 0.65 : 0.0;
    float3 src = sampleColorCAS(colorTex, samp, in.uv, u.texelSize, casStrength);

    if (u.fogIntensity > 0.001) {
        float viewDist = linearizeDepth(normDepth, u.nearPlane, u.farPlane);
        float3 skyProbeTop = srgbToLinear(colorTex.sample(samp, float2(0.5, 0.14)).rgb);
        float3 skyProbeMid = srgbToLinear(colorTex.sample(samp, float2(0.5, 0.24)).rgb);
        float3 sampledSky = mix(skyProbeTop, skyProbeMid, 0.5);
        float sceneLuma = clamp(luminance(sampledSky), 0.03, 0.95);
        float3 softSkyTint = float3(0.58, 0.74, 0.95) * (sceneLuma * 1.15);
        float3 fogColor = mix(softSkyTint, sampledSky, 0.55);

        if (!isSky) {
            float dNorm = max(viewDist - 12.0, 0.0);
            float fogFactor = 1.0 - exp(-pow(dNorm * 0.0072, 1.25) * u.fogIntensity);
            fogFactor = clamp(fogFactor, 0.0, 0.72);
            src = mix(src, fogColor, fogFactor);
        } else {
            float band = exp(-pow(abs(in.uv.y - 0.52) * 5.0, 2.0));
            src += fogColor * (band * 0.03 * u.fogIntensity);
        }
    }

    if (u.bloomIntensity > 0.001) {
        float3 bloom = bloomTex.sample(samp, in.uv).rgb;
        src += bloom * (u.bloomIntensity * 0.45);
    }

    float3 mapped = softFilmicTonemap(src * u.exposure);

    if (u.vibrance > 0.001) {
        mapped = clamp(applyVibranceLinear(mapped, u.vibrance), 0.0, 1.0);
    }

    if (u.vignetteSharpen > 0.5) {
        float2 centered = in.uv * 2.0 - 1.0;
        float distSq = dot(centered, centered);
        float vig = 1.0 - smoothstep(0.65, 2.10, distSq) * 0.11;
        mapped *= vig;
    }

    float3 outColor = (u.encodeSRGB > 0.5) ? linearToSrgb(mapped) : mapped;
    return float4(safeFinalRGB(outColor), 1.0);
}
)MSL";

} // namespace metalrtx

#endif /* METALRTX_SHADERS_H */
