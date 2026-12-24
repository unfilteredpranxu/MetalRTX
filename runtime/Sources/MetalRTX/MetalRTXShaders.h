#ifndef METALRTX_SHADERS_H
#define METALRTX_SHADERS_H

#include <cstdint>

// Embedded Metal Shading Language (MSL) pipelines for MetalRTX v0.7.4.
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
// for MetalRTX v0.7.4 shaders (leaves [[buffer(0)]] 368-byte ABI untouched).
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

// Pack-aware synthetic G-buffer & screen-space directional shadow uniforms (64 bytes).
struct MRTXSynthGBufferUniforms {
    float texelSizeX;
    float texelSizeY;
    float isDepthReversed;
    float nearPlane;
    float farPlane;
    float skyLightLevel;
    float blockLightLevel;
    float ssShadowsEnabled;
    float sunViewX;
    float sunViewY;
    float sunViewZ;
    float _pad0;
    int32_t lightmapChannelsMode; // 0=rg, 1=gb, 2=ba, 3=a
    int32_t normalEncodingMode;   // 0=view_01, 1=world_01, 2=octahedral
    int32_t dimensionId;          // 0=Overworld, -1=Nether, 1=End
    float _pad1;
};
static_assert(sizeof(MRTXSynthGBufferUniforms) == 64, "MRTXSynthGBufferUniforms must stay 64 bytes");

// Separate shadow cascade matrix contract bound at [[buffer(2)]] (256 bytes).
// Keeps MRTXExtendedUniforms (592 B) and all existing ABIs 100% untouched.
struct MRTXShadowUniforms {
    float shadowModelView[16];
    float shadowModelViewInverse[16];
    float shadowProjection[16];
    float shadowProjectionInverse[16];
};
static_assert(sizeof(MRTXShadowUniforms) == 256, "MRTXShadowUniforms must stay 256 bytes");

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
            if (peak > 0.85) {
                // Continuous smooth HDR shoulder (zero discontinuity at peak=1.0; leaves LDR <= 0.85 untouched).
                float3 aces = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
                float tAces = smoothstep(0.85, 2.0, peak);
                float3 mapped = mix(c, aces, tAces);
                if (peak > 20.0) {
                    float3 logC = pow(clamp(log2(1.0 + c) / max(log2(1.0 + peak), 1.0), 0.0, 1.0), float3(1.0 / 1.4));
                    float tLog = smoothstep(20.0, 64.0, peak);
                    mapped = mix(mapped, logC, tLog);
                }
                c = mapped;
            }
        }
    }
    return float4(safeFinalRGB(c), 1.0);
}

// Deep 1-frame GPU diagnostic pixel probe kernel (16x12 stratified grid across screen).
// Outputs 7 float4s per checkpoint index:
//   [0] avgRGBA, [1] minRGBA, [2] maxRGBA,
//   [3] (skyAvgR, skyAvgG, skyAvgB, skyCount),
//   [4] (terrAvgR, terrAvgG, terrAvgB, terrCount),
//   [5] (nanCount, infCount, negCount, validCount),
//   [6] (quadLumaTL, quadLumaTR, quadLumaBL, quadLumaBR).
kernel void mrtx_probe_cs(
    texture2d<float, access::read> srcTex [[texture(0)]],
    depth2d<float, access::read> depthTex [[texture(1)]],
    device float4 *outSamples [[buffer(0)]],
    constant uint &baseIndex [[buffer(1)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    uint w = max(srcTex.get_width(), 1u);
    uint h = max(srcTex.get_height(), 1u);
    uint dw = max(depthTex.get_width(), 1u);
    uint dh = max(depthTex.get_height(), 1u);

    float4 sumAll = float4(0.0);
    float4 minAll = float4(1e30);
    float4 maxAll = float4(-1e30);
    float3 sumSky = float3(0.0);
    float3 sumTerr = float3(0.0);
    float skyCnt = 0.0;
    float terrCnt = 0.0;
    float nanCnt = 0.0;
    float infCnt = 0.0;
    float negCnt = 0.0;
    float validCnt = 0.0;
    float4 quadSum = float4(0.0);
    float4 quadCnt = float4(0.0);

    const uint gx = 16u;
    const uint gy = 12u;
    for (uint iy = 0u; iy < gy; ++iy) {
        float v = (float(iy) + 0.5) / float(gy);
        for (uint ix = 0u; ix < gx; ++ix) {
            float u = (float(ix) + 0.5) / float(gx);
            uint2 coord = uint2(min(uint(u * float(w)), w - 1u), min(uint(v * float(h)), h - 1u));
            uint2 dcoord = uint2(min(uint(u * float(dw)), dw - 1u), min(uint(v * float(dh)), dh - 1u));
            float4 px = srcTex.read(coord);
            float d = depthTex.read(dcoord);

            bool hasBad = false;
            for (uint c = 0u; c < 4u; ++c) {
                float val = px[c];
                if (isnan(val)) { nanCnt += 1.0; hasBad = true; }
                else if (isinf(val)) { infCnt += 1.0; hasBad = true; }
                else if (c < 3u && val < -1e-4) { negCnt += 1.0; }
            }
            if (!hasBad) {
                sumAll += px;
                minAll = min(minAll, px);
                maxAll = max(maxAll, px);
                validCnt += 1.0;
                float lum = dot(px.rgb, float3(0.2126, 0.7152, 0.0722));
                uint qi = (v >= 0.5 ? 2u : 0u) + (u >= 0.5 ? 1u : 0u);
                quadSum[qi] += lum;
                quadCnt[qi] += 1.0;
                if (d >= 0.9995) {
                    sumSky += px.rgb;
                    skyCnt += 1.0;
                } else {
                    sumTerr += px.rgb;
                    terrCnt += 1.0;
                }
            }
        }
    }

    uint offset = baseIndex * 7u;
    if (validCnt > 0.0) {
        outSamples[offset + 0u] = sumAll / validCnt;
        outSamples[offset + 1u] = minAll;
        outSamples[offset + 2u] = maxAll;
    } else {
        outSamples[offset + 0u] = float4(0.0);
        outSamples[offset + 1u] = float4(0.0);
        outSamples[offset + 2u] = float4(0.0);
    }
    outSamples[offset + 3u] = float4(skyCnt > 0.0 ? (sumSky / skyCnt) : float3(0.0), skyCnt);
    outSamples[offset + 4u] = float4(terrCnt > 0.0 ? (sumTerr / terrCnt) : float3(0.0), terrCnt);
    outSamples[offset + 5u] = float4(nanCnt, infCnt, negCnt, validCnt);
    outSamples[offset + 6u] = float4(
        quadCnt.x > 0.0 ? (quadSum.x / quadCnt.x) : 0.0,
        quadCnt.y > 0.0 ? (quadSum.y / quadCnt.y) : 0.0,
        quadCnt.z > 0.0 ? (quadSum.z / quadCnt.z) : 0.0,
        quadCnt.w > 0.0 ? (quadSum.w / quadCnt.w) : 0.0
    );
}

// Depth buffer probe kernel for [DEPTH_PROBE]: reports (min, max, avg, skyPct) and (terrPct, zeroPct, total, 0).
kernel void mrtx_depth_probe_cs(
    depth2d<float, access::read> depthTex [[texture(0)]],
    device float4 *outData [[buffer(0)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    uint w = max(depthTex.get_width(), 1u);
    uint h = max(depthTex.get_height(), 1u);
    float minD = 1e30;
    float maxD = -1e30;
    float sumD = 0.0;
    float skyCnt = 0.0;
    float terrCnt = 0.0;
    float zeroCnt = 0.0;
    float total = 0.0;
    const uint gx = 16u;
    const uint gy = 12u;
    for (uint iy = 0u; iy < gy; ++iy) {
        float v = (float(iy) + 0.5) / float(gy);
        for (uint ix = 0u; ix < gx; ++ix) {
            float u = (float(ix) + 0.5) / float(gx);
            uint2 coord = uint2(min(uint(u * float(w)), w - 1u), min(uint(v * float(h)), h - 1u));
            float d = depthTex.read(coord);
            if (isfinite(d)) {
                minD = min(minD, d);
                maxD = max(maxD, d);
                sumD += d;
                if (d >= 0.9995) skyCnt += 1.0;
                else terrCnt += 1.0;
                if (d <= 0.0001) zeroCnt += 1.0;
                total += 1.0;
            }
        }
    }
    if (total > 0.0) {
        outData[0] = float4(minD, maxD, sumD / total, 100.0 * skyCnt / total);
        outData[1] = float4(100.0 * terrCnt / total, 100.0 * zeroCnt / total, total, 0.0);
    } else {
        outData[0] = float4(0.0);
        outData[1] = float4(0.0);
    }
}

// Same [DEPTH_PROBE] kernel for R32Float texture2d (MRTX_OpaqueDepth).
kernel void mrtx_tex_depth_probe_cs(
    texture2d<float, access::read> depthTex [[texture(0)]],
    device float4 *outData [[buffer(0)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    uint w = max(depthTex.get_width(), 1u);
    uint h = max(depthTex.get_height(), 1u);
    float minD = 1e30;
    float maxD = -1e30;
    float sumD = 0.0;
    float skyCnt = 0.0;
    float terrCnt = 0.0;
    float zeroCnt = 0.0;
    float total = 0.0;
    const uint gx = 16u;
    const uint gy = 12u;
    for (uint iy = 0u; iy < gy; ++iy) {
        float v = (float(iy) + 0.5) / float(gy);
        for (uint ix = 0u; ix < gx; ++ix) {
            float u = (float(ix) + 0.5) / float(gx);
            uint2 coord = uint2(min(uint(u * float(w)), w - 1u), min(uint(v * float(h)), h - 1u));
            float d = depthTex.read(coord).r;
            if (isfinite(d)) {
                minD = min(minD, d);
                maxD = max(maxD, d);
                sumD += d;
                if (d >= 0.9995) skyCnt += 1.0;
                else terrCnt += 1.0;
                if (d <= 0.0001) zeroCnt += 1.0;
                total += 1.0;
            }
        }
    }
    if (total > 0.0) {
        outData[0] = float4(minD, maxD, sumD / total, 100.0 * skyCnt / total);
        outData[1] = float4(100.0 * terrCnt / total, 100.0 * zeroCnt / total, total, 0.0);
    } else {
        outData[0] = float4(0.0);
        outData[1] = float4(0.0);
    }
}

struct MRTXSynthGBufferUniforms {
    float2 texelSize;
    float isDepthReversed;
    float nearPlane;
    float farPlane;
    float skyLightLevel;
    float blockLightLevel;
    float ssShadowsEnabled;
    float sunViewX;
    float sunViewY;
    float sunViewZ;
    float _pad0;
    int lightmapChannelsMode;
    int normalEncodingMode;
    int dimensionId;
    float _pad1;
};

static inline float2 mrtxEncodeOctahedral(float3 n) {
    float sum = abs(n.x) + abs(n.y) + abs(n.z);
    float3 p = (sum > 1e-6) ? (n / sum) : float3(0.0, 0.0, 1.0);
    float2 enc = (p.z >= 0.0) ? p.xy : ((1.0 - abs(p.yx)) * select(float2(-1.0), float2(1.0), p.xy >= 0.0));
    return clamp(enc * 0.5 + 0.5, 0.0, 1.0);
}

// Lightweight half-res Screen-Space Directional Shadow raymarcher (10 steps with noise jitter).
fragment float4 mrtx_synth_shadow_frag(
    FullscreenOut in [[stage_in]],
    depth2d<float> depthTex0 [[texture(0)]],
    texture2d<float> noiseTex [[texture(1)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXSynthGBufferUniforms &su [[buffer(0)]]
) {
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    float dC = depthTex0.sample(nearSamp, uvC);
    float nC = clamp(normalizeDepth(dC, su.isDepthReversed), 0.0, 1.0);
    if (su.ssShadowsEnabled < 0.5 || nC >= 0.9995 || su.dimensionId != 0) {
        return float4(1.0, 1.0, 1.0, 1.0);
    }

    float zC = linearizeDepth(nC, su.nearPlane, su.farPlane);
    float3 pC = reconstructViewPos(uvC, dC, su.isDepthReversed, su.nearPlane, su.farPlane, max(su.texelSize, float2(1e-5)));
    float3 sunDir = float3(su.sunViewX, su.sunViewY, su.sunViewZ);
    float sLenSq = dot(sunDir, sunDir);
    sunDir = (sLenSq > 1e-6) ? (sunDir * rsqrt(sLenSq)) : float3(0.35, 0.78, 0.52);

    float2 jitterUV = fract(uvC * (1.0 / max(su.texelSize * 256.0, float2(1e-4))));
    float jitter = noiseTex.sample(nearSamp, jitterUV).r;

    float2 rayDirUV = float2(sunDir.x, -sunDir.y) * 0.065;
    float rayLen = max(length(rayDirUV), 1e-4);
    rayDirUV = (rayDirUV / rayLen) * min(rayLen, 0.08);
    float stepZ = sunDir.z * 0.55;

    float occlusion = 0.0;
    const int kSteps = 10;
    for (int i = 1; i <= kSteps; ++i) {
        float t = (float(i) - 0.5 + jitter * 0.65) / float(kSteps);
        float2 suv = uvC + rayDirUV * t;
        if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0) break;
        float sd = depthTex0.sample(nearSamp, suv);
        float sn = clamp(normalizeDepth(sd, su.isDepthReversed), 0.0, 1.0);
        if (sn >= 0.9995) continue;
        float sz = linearizeDepth(sn, su.nearPlane, su.farPlane);
        float expectedZ = zC + stepZ * (t * 6.0);
        float diff = expectedZ - sz;
        if (diff > 0.08 && diff < (1.2 + zC * 0.08)) {
            occlusion += (1.0 - t * 0.45);
        }
    }
    (void)pC;
    float shadow = clamp(1.0 - (occlusion / float(kSteps)) * 0.85, 0.35, 1.0);
    return float4(shadow, shadow, shadow, 1.0);
}

struct SynthGBufferOut {
    float4 outScene    [[color(0)]]; // mapped dynamically to colortex[sceneColorSlot]
    float4 outLightmap [[color(1)]]; // mapped dynamically to colortex[lightmapSlot]
    float4 outNormal   [[color(2)]]; // mapped dynamically to colortex[normalSlot]
    float4 outMaterial [[color(3)]]; // mapped dynamically to colortex[materialSlot]
};

// Pack-aware synthetic G-buffer pre-pass (v0.7.4).
// Writes real live scene color into sceneColorSlot, real outdoor skylight + blocklight into
// lightmapSlot/lightmapChannels, smooth reconstructed view/world/octahedral normals into normalSlot,
// and sky/terrain material mask into materialSlot.
fragment SynthGBufferOut mrtx_synth_gbuffer_frag(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex0 [[texture(1)]],
    texture2d<float> depthTex1 [[texture(2)]],
    texture2d<float> ssShadowTex [[texture(3)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXSynthGBufferUniforms &su [[buffer(0)]]
) {
    float2 t = max(su.texelSize, float2(1e-5));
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

    float nC = clamp(normalizeDepth(dC, su.isDepthReversed), 0.0, 1.0);
    float nOpaque = clamp(normalizeDepth(depthTex1.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    bool isSky = (nC >= 0.9995);

    float zC = linearizeDepth(nC, su.nearPlane, su.farPlane);
    float zOpaque = linearizeDepth(nOpaque, su.nearPlane, su.farPlane);
    float waterMask = (!isSky && nOpaque > nC && (zOpaque - zC) > 0.04) ? 1.0 : 0.0;

    float3 linCol = srgbToLinear(cleanCol);
    float lum = luminance(linCol);
    float warmth = clamp((linCol.r - linCol.b) * 1.4, 0.0, 1.0);
    float emissive = isSky ? 0.0 : clamp(smoothstep(0.62, 1.15, lum) * (0.45 + 0.55 * warmth), 0.0, 1.0);

    // Subtle screen-space directional sun contact shading on non-sky, non-emissive terrain.
    float ssShadow = (su.ssShadowsEnabled > 0.5 && !isSky && su.dimensionId == 0)
        ? clamp(ssShadowTex.sample(linSamp, uvC).r, 0.35, 1.0)
        : 1.0;
    float shadowGain = mix(1.0, mix(0.76, 1.0, ssShadow), 1.0 - emissive);
    float3 shadedCol = cleanCol * shadowGain;

    // 4-tap closer-derivative view-space normal with strict zero-length NaN guard.
    float3 pC = reconstructViewPos(uvC, dC, su.isDepthReversed, su.nearPlane, su.farPlane, t);
    float3 pL = reconstructViewPos(clamp(uvC + float2(-t.x, 0.0), 0.0, 1.0), dL, su.isDepthReversed, su.nearPlane, su.farPlane, t);
    float3 pR = reconstructViewPos(clamp(uvC + float2( t.x, 0.0), 0.0, 1.0), dR, su.isDepthReversed, su.nearPlane, su.farPlane, t);
    float3 pU = reconstructViewPos(clamp(uvC + float2(0.0, -t.y), 0.0, 1.0), dU, su.isDepthReversed, su.nearPlane, su.farPlane, t);
    float3 pD = reconstructViewPos(clamp(uvC + float2(0.0,  t.y), 0.0, 1.0), dD, su.isDepthReversed, su.nearPlane, su.farPlane, t);

    float3 dX = (abs(pR.z - pC.z) < abs(pC.z - pL.z)) ? (pR - pC) : (pC - pL);
    float3 dY = (abs(pD.z - pC.z) < abs(pC.z - pU.z)) ? (pD - pC) : (pC - pU);
    float3 rawN = cross(dX, dY);
    float lenSq = dot(rawN, rawN);
    float3 safeN = (isSky || !isfinite(lenSq) || lenSq <= 1e-8)
        ? float3(0.0, 0.0, -1.0)
        : (rawN * rsqrt(lenSq));

    // Real outdoor skylight + blocklight modulated by ssShadow & emissives.
    float sl = isSky ? 1.0 : clamp(su.skyLightLevel * mix(0.82, 1.0, ssShadow), 0.08, 1.0);
    float bl = isSky ? 0.0 : clamp(max(su.blockLightLevel, emissive), 0.0, 1.0);

    float4 lmOut;
    if (su.lightmapChannelsMode == 1) {
        // "gb" (SEUS-v11: .r=matID, .g=blockLight, .b=skyLight, .a=1.0)
        lmOut = float4(isSky ? 1.0 : 0.0, bl, sl, 1.0);
    } else if (su.lightmapChannelsMode == 2) {
        // "ba" (Complementary: .r=smoothness, .g=materialMask, .b=skyLightFactor, .a=1.0)
        lmOut = float4(waterMask * 0.8, 0.0, sl, 1.0);
    } else if (su.lightmapChannelsMode == 3) {
        // "a"
        lmOut = float4(emissive, bl, waterMask, sl);
    } else {
        // "rg" (SEUS-Renewed: .r=torch/blockLight, .g=skyLight, .b=emissive, .a=parallaxShadow)
        lmOut = float4(bl, sl, emissive, ssShadow);
    }

    float4 normOut;
    if (su.normalEncodingMode == 2) {
        float2 oct = mrtxEncodeOctahedral(safeN);
        normOut = float4(oct.x, oct.y, bl, 1.0);
    } else {
        normOut = float4(safeN * 0.5 + 0.5, 1.0);
    }

    // Material ID encoding (SEUS-Renewed colortex3): 0 = sky, 1 = land/terrain, 6 = water.
    // Never write 0.0 on terrain (SEUS-Renewed treats matID == 0 as sky and overwrites terrain with clouds).
    // For water, .g carries skylight because SEUS-Renewed reads composite.g as water's mcLightmap.g.
    float matIdNorm = isSky ? 0.0 : ((waterMask > 0.5) ? (6.0 / 255.0) : (1.0 / 255.0));
    float matGreen  = (waterMask > 0.5) ? sl : 0.0;
    float4 matOut = float4(waterMask * 0.8, matGreen, matIdNorm, 1.0);

    SynthGBufferOut out;
    out.outScene = float4(shadedCol, 1.0);
    out.outLightmap = lmOut;
    out.outNormal = normOut;
    out.outMaterial = matOut;
    return out;
}

// Optional Vibrant Visuals G-buffer bridge pre-pass (v0.7.4).
// Used ONLY when VV opaque G-buffer (c0=RGBA16Uint, c1=RGBA8Unorm, c2=RGBA16Float) is active.
// Standard (Fancy) mode continues using mrtx_synth_gbuffer_frag untouched.
// View-space basis rows + expGain (mvRows[0].w) + hasLitHDR flag (mvRows[2].w) are passed via
// a separate 48-byte float4[3] buffer at [[buffer(1)]] so MRTXSynthGBufferUniforms (64 B) stays intact.
fragment SynthGBufferOut mrtx_vv_gbuffer_bridge_frag(
    FullscreenOut in [[stage_in]],
    texture2d<uint> vvGbufC0 [[texture(0)]],
    texture2d<float> vvGbufC1 [[texture(1)]],
    texture2d<float> vvGbufC2 [[texture(2)]],
    texture2d<float> vvOpaqueDepth [[texture(3)]],
    texture2d<float> vvPostWaterDepth [[texture(4)]],
    texture2d<float> vvLitHDR [[texture(5)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXSynthGBufferUniforms &su [[buffer(0)]],
    constant float4 *mvRows [[buffer(1)]]
) {
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    // Raw unlit albedo from VV C1 (RGBA8Unorm).
    float3 rawAlbedo = vvGbufC1.sample(linSamp, uvC).rgb;
    float3 cleanAlbedo = float3(
        isfinite(rawAlbedo.r) ? clamp(rawAlbedo.r, 0.0, 4.0) : 0.0,
        isfinite(rawAlbedo.g) ? clamp(rawAlbedo.g, 0.0, 4.0) : 0.0,
        isfinite(rawAlbedo.b) ? clamp(rawAlbedo.b, 0.0, 4.0) : 0.0
    );

    // Final full-res pre-blit VV HDR scene color (P74 RG11B10Float -> RGBA16Float)
    // scaled by flicker-free adaptive exposure gain (mvRows[0].w, clamped [1.0, 14.0])
    // to bring Bedrock's ~10x darker pre-exposure linear HDR into Iris-expected radiance.
    float hasLitHDR = mvRows[2].w;
    float expGain = isfinite(mvRows[0].w) ? clamp(mvRows[0].w, 1.0, 14.0) : 1.0;
    float3 rawLit = (hasLitHDR > 0.5) ? (vvLitHDR.sample(linSamp, uvC).rgb * expGain) : cleanAlbedo;
    float3 cleanLit = float3(
        isfinite(rawLit.r) ? clamp(rawLit.r, 0.0, 65000.0) : 0.0,
        isfinite(rawLit.g) ? clamp(rawLit.g, 0.0, 65000.0) : 0.0,
        isfinite(rawLit.b) ? clamp(rawLit.b, 0.0, 65000.0) : 0.0
    );

    float dOpaque = clamp(normalizeDepth(vvOpaqueDepth.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    float dPostW  = clamp(normalizeDepth(vvPostWaterDepth.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    bool isSky = (dOpaque >= 0.9999);
    bool isWater = (!isSky && abs(dPostW - dOpaque) > 1e-6 && dPostW < dOpaque);
    float waterMask = isWater ? 1.0 : 0.0;

    // Verified from [VV_GBUF_PROBE]: VV C2 terrAvg=(0.053,0.924,0,0) -> world-space [-1,1] (+Y up).
    float3 rawWorldN = vvGbufC2.sample(nearSamp, uvC).xyz;
    float wLenSq = dot(rawWorldN, rawWorldN);
    float3 worldN = (isSky || !isfinite(wLenSq) || wLenSq <= 1e-6)
        ? float3(0.0, 1.0, 0.0)
        : (rawWorldN * rsqrt(wLenSq));

    // Sample C0 (RGBA16Uint) to keep binding valid for future bitfield decoding.
    uint2 c0Size = uint2(max(vvGbufC0.get_width(), 1u), max(vvGbufC0.get_height(), 1u));
    uint2 c0Coord = uint2(min(uint(uvC.x * float(c0Size.x)), c0Size.x - 1u),
                          min(uint(uvC.y * float(c0Size.y)), c0Size.y - 1u));
    uint4 c0Px = vvGbufC0.read(c0Coord);
    (void)c0Px;

    // Exposure-normalized per-pixel lightmap estimate.
    // In Iris, skyLight represents sky openness (~0.55..1.0 outdoors even at night), not day brightness.
    float litLum = max(luminance(cleanLit), 0.0);
    float albLum = max(luminance(cleanAlbedo), 0.04);
    float normRatio = clamp(litLum / albLum, 0.0, 2.0);
    float upBias = clamp(worldN.y * 0.5 + 0.5, 0.0, 1.0);
    float ratioSky = smoothstep(0.05, 1.10, normRatio);
    float baseOpen = mix(0.45, 0.92, upBias);
    float rawSky = mix(baseOpen * clamp(normRatio * 2.2, 0.15, 1.0), 1.0, ratioSky * 0.85);
    float sl = isSky ? 1.0 : clamp(rawSky, 0.10, 1.0);

    // Conservative warm-excess + high-peak blockLight estimate (gated so dim night noise stays 0).
    float litWarm = cleanLit.r - cleanLit.b;
    float albWarm = cleanAlbedo.r - cleanAlbedo.b;
    float warmExcess = (litLum > 0.15) ? max(litWarm - albWarm * normRatio, 0.0) : 0.0;
    float peakEmissive = smoothstep(1.2, 2.8, litLum);
    float bl = isSky ? 0.0 : clamp(max(warmExcess * 1.4, peakEmissive), 0.0, 1.0);
    float emissive = isSky ? 0.0 : clamp(max(smoothstep(1.1, 2.2, litLum), bl * 0.85), 0.0, 1.0);

    float4 lmOut;
    if (su.lightmapChannelsMode == 1) {
        lmOut = float4(isSky ? 1.0 : 0.0, bl, sl, 1.0);
    } else if (su.lightmapChannelsMode == 2) {
        lmOut = float4(waterMask * 0.8, 0.0, sl, 1.0);
    } else if (su.lightmapChannelsMode == 3) {
        lmOut = float4(emissive, bl, waterMask, sl);
    } else {
        lmOut = float4(bl, sl, emissive, 1.0);
    }

    float3 viewN = float3(
        dot(mvRows[0].xyz, worldN),
        dot(mvRows[1].xyz, worldN),
        dot(mvRows[2].xyz, worldN)
    );
    float vLenSq = dot(viewN, viewN);
    float3 safeViewN = (isSky || !isfinite(vLenSq) || vLenSq <= 1e-6)
        ? float3(0.0, 0.0, -1.0)
        : (viewN * rsqrt(vLenSq));

    float4 normOut;
    if (su.normalEncodingMode == 2) {
        float2 oct = mrtxEncodeOctahedral(worldN);
        normOut = float4(oct.x, oct.y, bl, 1.0);
    } else if (su.normalEncodingMode == 1) {
        normOut = float4(worldN * 0.5 + 0.5, 1.0);
    } else {
        normOut = float4(safeViewN * 0.5 + 0.5, 1.0);
    }

    float matIdNorm = isSky ? 0.0 : (isWater ? (6.0 / 255.0) : (1.0 / 255.0));
    float matGreen  = isWater ? sl : 0.0;
    float4 matOut = float4(waterMask * 0.8, matGreen, matIdNorm, 1.0);

    SynthGBufferOut out;
    out.outScene = float4(cleanLit, 1.0);
    out.outLightmap = lmOut;
    out.outNormal = normOut;
    out.outMaterial = matOut;
    return out;
}

// Lightweight 1-thread VV adaptive exposure & eyeBrightness sampler (16x12 grid, zero stall).
kernel void mrtx_vv_exposure_cs(
    texture2d<float, access::read> litTex [[texture(0)]],
    texture2d<float, access::read> albTex [[texture(1)]],
    texture2d<float, access::read> depthTex [[texture(2)]],
    device float4 *outStats [[buffer(0)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    uint lw = max(litTex.get_width(), 1u), lh = max(litTex.get_height(), 1u);
    uint aw = max(albTex.get_width(), 1u), ah = max(albTex.get_height(), 1u);
    uint dw = max(depthTex.get_width(), 1u), dh = max(depthTex.get_height(), 1u);

    float sumTerrLit = 0.0, sumTerrAlb = 0.0, sumAllLit = 0.0, maxLit = 0.0;
    float terrCnt = 0.0, skyCnt = 0.0, sumWarm = 0.0;
    for (uint iy = 0u; iy < 12u; ++iy) {
        float v = (float(iy) + 0.5) / 12.0;
        for (uint ix = 0u; ix < 16u; ++ix) {
            float u = (float(ix) + 0.5) / 16.0;
            float3 lc = litTex.read(uint2(min(uint(u * float(lw)), lw - 1u), min(uint(v * float(lh)), lh - 1u))).rgb;
            float3 ac = albTex.read(uint2(min(uint(u * float(aw)), aw - 1u), min(uint(v * float(ah)), ah - 1u))).rgb;
            float d = depthTex.read(uint2(min(uint(u * float(dw)), dw - 1u), min(uint(v * float(dh)), dh - 1u))).r;
            if (!isfinite(lc.r) || !isfinite(lc.g) || !isfinite(lc.b)) continue;
            lc = max(lc, float3(0.0));
            ac = isfinite(ac.r) && isfinite(ac.g) && isfinite(ac.b) ? max(ac, float3(0.0)) : float3(0.0);
            float ll = luminance(lc);
            float al = luminance(ac);
            sumAllLit += ll;
            maxLit = max(maxLit, max(lc.r, max(lc.g, lc.b)));
            if (d >= 0.9999) {
                skyCnt += 1.0;
            } else {
                sumTerrLit += ll;
                sumTerrAlb += al;
                sumWarm += max(lc.r - lc.b, 0.0);
                terrCnt += 1.0;
            }
        }
    }
    float totalCnt = max(terrCnt + skyCnt, 1.0);
    float td = max(terrCnt, 1.0);
    outStats[0] = float4(sumTerrLit / td, sumTerrAlb / td, sumAllLit / totalCnt, maxLit);
    outStats[1] = float4(skyCnt / totalCnt, terrCnt, skyCnt, sumWarm / td);
}

// Vibrant Visuals X-Ray debug shader (v0.7.4).
// mode (stored in u.exposure): 1=Albedo, 2=Normals, 3=Depth, 4=Shadow0, 5=Lit/Alb.
// Uses PostProcessUniforms (48 B) unchanged so all ABIs remain untouched.
fragment float4 mrtx_vv_debug_view_frag(
    FullscreenOut in [[stage_in]],
    texture2d<float> vvC1Albedo [[texture(0)]],
    texture2d<float> vvC2Normal [[texture(1)]],
    texture2d<float> vvPostWaterDepth [[texture(2)]],
    texture2d<float> vvShadow0 [[texture(3)]],
    texture2d<float> vvLitHDR [[texture(4)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    int mode = int(u.exposure + 0.5);
    float2 uvC = clamp(in.uv, 0.0, 1.0);

    float3 albedo = vvC1Albedo.sample(linSamp, uvC).rgb;
    albedo = float3(
        isfinite(albedo.r) ? clamp(albedo.r, 0.0, 4.0) : 0.0,
        isfinite(albedo.g) ? clamp(albedo.g, 0.0, 4.0) : 0.0,
        isfinite(albedo.b) ? clamp(albedo.b, 0.0, 4.0) : 0.0
    );

    if (mode == 1) {
        return float4(safeFinalRGB(albedo), 1.0);
    }
    if (mode == 2) {
        float3 n = vvC2Normal.sample(nearSamp, uvC).xyz;
        float lenSq = dot(n, n);
        float3 safeN = (!isfinite(lenSq) || lenSq <= 1e-6) ? float3(0.0, 0.0, 0.0) : (n * rsqrt(lenSq));
        return float4(safeFinalRGB(safeN * 0.5 + 0.5), 1.0);
    }
    if (mode == 3) {
        float dRaw = clamp(normalizeDepth(vvPostWaterDepth.sample(nearSamp, uvC).r, u.isDepthReversed), 0.0, 1.0);
        if (dRaw >= 0.99999) {
            return float4(0.0, 0.0, 0.0, 1.0);
        }
        float zLin = linearizeDepth(dRaw, u.nearPlane, u.farPlane);
        float vis = clamp(1.0 - log2(1.0 + max(zLin, 0.0)) / log2(1.0 + 160.0), 0.0, 1.0);
        return float4(vis, vis, vis, 1.0);
    }
    if (mode == 4) {
        float sd = vvShadow0.sample(nearSamp, uvC).r;
        float v = isfinite(sd) ? clamp((sd - 0.5) * 2.5, 0.0, 1.0) : 0.0;
        return float4(v, v, v, 1.0);
    }
    if (mode == 5) {
        float3 lit = vvLitHDR.sample(linSamp, uvC).rgb;
        lit = float3(
            isfinite(lit.r) ? max(lit.r, 0.0) : 0.0,
            isfinite(lit.g) ? max(lit.g, 0.0) : 0.0,
            isfinite(lit.b) ? max(lit.b, 0.0) : 0.0
        );
        float3 ratio = clamp(lit / max(albedo, float3(0.001)), 0.0, 2.0) * 0.5;
        return float4(safeFinalRGB(ratio), 1.0);
    }
    return float4(safeFinalRGB(albedo), 1.0);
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
