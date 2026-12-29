#ifndef METALRTX_SHADERS_H
#define METALRTX_SHADERS_H

#include <cstdint>

// Embedded Metal Shading Language (MSL) pipelines for MetalRTX v0.8.0.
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
// for MetalRTX v0.8.0 shaders (leaves [[buffer(0)]] 368-byte ABI untouched).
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
    int32_t normalEncodingMode;   // 0=view_01, 1=world_01, 2=octahedral, 3=seus_spheremap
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
            if (u.vignetteSharpen > 1.5 && peak > 0.85) {
                // A universal pack already did its exposure and bloom. Fit
                // the display shoulder once, preserving RGB ratios and a
                // continuous unit slope at the knee.
                float shoulder = 1.0 - 0.0225 / (peak - 0.70);
                c *= shoulder / peak;
            } else if (peak > 0.85) {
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
// Read one real indexed corner on the GPU, including private Metal buffers.
kernel void mrtx_planb_material_probe(
    device const uint *stream [[buffer(0)]],
    device const ushort *indices [[buffer(1)]],
    constant uint4 &rangeInfo [[buffer(2)]],
    device float4 *samples [[buffer(3)]],
    texture2d<float, access::read> atlas [[texture(0)]],
    texture2d<float, access::read> lightmap [[texture(1)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) return;
    // Sample an interior texel. A single vertex lies on an atlas tile
    // boundary and may address the transparent neighbour instead.
    float2 center = float2(0);
    for (uint i = 0; i < 3; ++i) {
        uint at = rangeInfo.x + i * rangeInfo.y;
        uint ix = uint(indices[at]);
        if (rangeInfo.y == 2u) ix |= uint(indices[at+1u]) << 16;
        ix += rangeInfo.z;
        if (ix >= rangeInfo.w) return;
        uint packedUV = stream[ix*5u + 3u];
        center += float2(uint2(packedUV, packedUV >> 16) & uint2(32767u)) / (3.f * 32768.f);
    }
    uint idx = uint(indices[rangeInfo.x]);
    if (rangeInfo.y == 2u) idx |= uint(indices[rangeInfo.x + 1u]) << 16;
    idx += rangeInfo.z;
    if (idx >= rangeInfo.w) return;
    uint word = idx * 5u;
    uint2 uv = uint2(stream[word + 3u] & 65535u, stream[word + 3u] >> 16);
    uint2 lm = uint2(stream[word + 4u] & 65535u, stream[word + 4u] >> 16);
    float2 st = center;
    uint lmMax = max(lm.x, lm.y);
    float2 levels = float2(lm) / (lmMax <= 15u ? 15.0f : (lmMax <= 240u ? 240.0f : 65535.0f));
    uint2 size = uint2(atlas.get_width(), atlas.get_height());
    samples[4] = float4(float2(uv), float2(lm));
    samples[5] = float4(as_type<uchar4>(stream[word + 2u])) / 255.0f;
    samples[6] = atlas.read(min(uint2(st * float2(size)), size - 1u));
    samples[7] = lightmap.read(uint2(round(levels * 15.0f)));
    samples[8] = float4(st, float(atlas.get_num_mip_levels()), 1.0f);
}

// One threadgroup, no CPU wait. Use only native clear-depth pixels as
// sky, and the unlit-by-blocks column of the 16x16 Bedrock lightmap.
kernel void mrtx_planb_daylight(
    texture2d<float, access::read> scene [[texture(0)]],
    depth2d<float, access::read> depth [[texture(1)]],
    texture2d<float, access::read> lightmap [[texture(2)]],
    device float2 *outValue [[buffer(0)]],
    constant uint &reverseZ [[buffer(1)]],
    uint i [[thread_index_in_threadgroup]]
) {
    threadgroup float2 sums[64];
    const float3 luma = float3(.2126f,.7152f,.0722f);
    float2 total = 0;
    for (uint k=i;k<192;k+=64) {
        uint2 xy = (uint2(k%16,k/16)*2u+1u) * uint2(scene.get_width(),scene.get_height()) / uint2(32,24);
        float z = depth.read(xy);
        if (z == (reverseZ ? 0.f : 1.f)) total += float2(dot(scene.read(xy).rgb,luma),1.f);
    }
    sums[i] = total;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!i) {
        float2 sum = 0;
        for (uint j=0;j<64;++j) sum += sums[j];
        *outValue = float2(sum.y ? sum.x/sum.y : -1.f,dot(lightmap.read(uint2(0,15)).rgb,luma));
    }
}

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
            outSamples[64u * 7u + baseIndex * gx * gy + iy * gx + ix] = float4(px.rgb, d);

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
                if (d >= 1.0f) {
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

static inline float2 mrtxEncodeSEUSSpheremap(float3 n) {
    float p = sqrt(max(n.z * 8.0 + 8.0, 1e-4));
    return clamp(n.xy / p + 0.5, 0.0, 1.0);
}

// ---------------------------------------------------------------------------
// Verified Bedrock 26.70 VV G-Buffer Decoder (METALRTX_V2_RE_SPEC.md Section 2)
// ---------------------------------------------------------------------------
struct VVGBufferDecoded {
    float3 albedo;        // unlit sRGB/linear albedo from C1.rgb
    float3 worldNormal;   // normalized world-space normal from C2.xy
    float3 viewNormal;    // normalized view-space normal
    float2 motionUV;      // currUV - prevUV from C2.zw
    float  roughness;     // [0, 1] from C0.x >> 8
    float  emissive;      // [0, 1] from C0.x & 0xFF
    float  metalness;     // [0, 1] from C1.a > 0.5019608
    float  subsurface;    // [0, 1] from C1.a < 0.4980392
    float  skyLight;      // [0, 1] from C0.w & 0xFF
    float3 blockLightRGB; // HDR-ish block light color from C0.yz
};

inline float3 decodeOctahedralNormal(float2 oct) {
    float3 n = float3(oct, 1.0 - abs(oct.x) - abs(oct.y));
    if (n.z < 0.0) {
        n.xy = (1.0 - abs(n.yx)) * (step(0.0, n.xy) * 2.0 - 1.0);
    }
    return fast::normalize(n);
}

inline VVGBufferDecoded decodeVVGBuffer(
    uint4 c0,
    float4 c1,
    float4 c2,
    float4x4 u_view)
{
    VVGBufferDecoded g;
    g.albedo = c1.rgb;

    // C0.x: (roughness << 8) | emissive
    g.roughness = float((c0.x >> 8u) & 255u) / 255.0;
    g.emissive  = float(c0.x & 255u) / 255.0;

    // C0.yz: RGBM block light (scaled by 1/6 on encode)
    float m = float(c0.z & 255u) / 255.0;
    float3 rgbm_rgb = float3(
        float((c0.y >> 8u) & 255u),
        float(c0.y & 255u),
        float((c0.z >> 8u) & 255u)
    ) / 255.0;
    g.blockLightRGB = rgbm_rgb * (m * 6.0);

    // C0.w: bits 0..7 = skyLight
    g.skyLight = float(c0.w & 255u) / 255.0;

    // C1.a: > 128/255 = metalness, <= 127/255 = subsurface
    g.metalness  = fast::clamp(2.007874012 * (c1.a - 0.501960814), 0.0, 1.0);
    g.subsurface = fast::clamp(2.007874012 * (0.498039216 - c1.a), 0.0, 1.0);

    // C2.xy: octahedral world-space normal; C2.zw: UV motion
    g.worldNormal = decodeOctahedralNormal(c2.xy);
    g.viewNormal  = fast::normalize((u_view * float4(g.worldNormal, 0.0)).xyz);
    g.motionUV    = c2.zw;
    return g;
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

// Pack-aware synthetic G-buffer pre-pass (v0.8.0).
// Writes real live scene color into sceneColorSlot, real outdoor skylight + blocklight into
// lightmapSlot/lightmapChannels, smooth reconstructed view/world/octahedral normals into normalSlot,
// and sky/terrain material mask into materialSlot.
// Both depth inputs here are native Metal samples. Unproject in GL clip
// space with the same inverse the pack receives, before any fullscreen Y flip.
static inline float3 planbViewPoint(float2 uv, float d, float reversed, float4x4 inverseProjection) {
    float z = normalizeDepth(d, reversed);
    float4 h = inverseProjection * float4(2.0 * uv.x - 1.0, 1.0 - 2.0 * uv.y, 2.0 * z - 1.0, 1.0);
    return h.xyz / h.w;
}

fragment SynthGBufferOut mrtx_synth_gbuffer_frag(
    FullscreenOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    depth2d<float> depthTex0 [[texture(1)]],
    texture2d<float> depthTex1 [[texture(2)]],
    texture2d<float> ssShadowTex [[texture(3)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXSynthGBufferUniforms &su [[buffer(0)]],
    constant float4x4 &inverseProjection [[buffer(1)]],
    constant float4x4 &inverseView [[buffer(2)]]
) {
    float2 t = max(su.texelSize, float2(1e-5));
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    float3 cleanCol = colorTex.sample(linSamp, uvC).rgb;

    float dC = depthTex0.sample(nearSamp, uvC);
    float dL = depthTex0.sample(nearSamp, clamp(uvC + float2(-t.x, 0.0), 0.0, 1.0));
    float dR = depthTex0.sample(nearSamp, clamp(uvC + float2( t.x, 0.0), 0.0, 1.0));
    float dU = depthTex0.sample(nearSamp, clamp(uvC + float2(0.0, -t.y), 0.0, 1.0));
    float dD = depthTex0.sample(nearSamp, clamp(uvC + float2(0.0,  t.y), 0.0, 1.0));

    float nC = clamp(normalizeDepth(dC, su.isDepthReversed), 0.0, 1.0);
    float nOpaque = clamp(normalizeDepth(depthTex1.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    bool isSky = nC >= 1.0;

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

    // Sky has no surface normal. Never divide by the homogeneous w of
    // a far-plane sample, including a sky neighbor of a terrain silhouette.
    float3 safeN = float3(0.0, 0.0, 1.0);
    if (!isSky) {
        float3 center = planbViewPoint(uvC, dC, su.isDepthReversed, inverseProjection);
        float3 dx = float3(0.0), dy = float3(0.0);
        if (uvC.x > t.x && normalizeDepth(dL, su.isDepthReversed) < 1.0)
            dx = center - planbViewPoint(uvC - float2(t.x, 0), dL, su.isDepthReversed, inverseProjection);
        if (uvC.x + t.x < 1.0 && normalizeDepth(dR, su.isDepthReversed) < 1.0) {
            float3 r = planbViewPoint(uvC + float2(t.x, 0), dR, su.isDepthReversed, inverseProjection) - center;
            if (dot(dx,dx) == 0.0 || abs(r.z) < abs(dx.z)) dx = r;
        }
        if (uvC.y > t.y && normalizeDepth(dU, su.isDepthReversed) < 1.0)
            dy = center - planbViewPoint(uvC - float2(0, t.y), dU, su.isDepthReversed, inverseProjection);
        if (uvC.y + t.y < 1.0 && normalizeDepth(dD, su.isDepthReversed) < 1.0) {
            float3 b = planbViewPoint(uvC + float2(0, t.y), dD, su.isDepthReversed, inverseProjection) - center;
            if (dot(dy,dy) == 0.0 || abs(b.z) < abs(dy.z)) dy = b;
        }
        float3 n = cross(dy, dx);
        float len2 = dot(n, n);
        if (len2 > 0.0) safeN = (dot(n, -center) < 0.0 ? -n : n) * rsqrt(len2);
    }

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

    float3 worldN = (inverseView * float4(safeN, 0.0)).xyz;
    float4 normOut;
    if (su.normalEncodingMode == 3) {
        normOut = float4(mrtxEncodeSEUSSpheremap(safeN), bl, 1.0);
    } else if (su.normalEncodingMode == 2) {
        normOut = float4(mrtxEncodeOctahedral(worldN), bl, 1.0);
    } else {
        float3 n = su.normalEncodingMode == 1 ? worldN : safeN;
        normOut = float4(n * 0.5 + 0.5, 1.0);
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

// Verified Vibrant Visuals G-buffer bridge pre-pass (v0.8.0).
// Used ONLY when VV opaque G-buffer (C0=RGBA16Uint, C1=RGBA8Unorm, C2=RGBA16Float) is active.
// Standard (Fancy) mode continues using mrtx_synth_gbuffer_frag untouched.
// Uses exact decodeVVGBuffer() / decodeOctahedralNormal() from METALRTX_V2_RE_SPEC.md:
//   C1.rgb -> true unlit albedo, C1.a -> metalness / subsurface
//   C2.xy  -> octahedral world-space normal (-> view normal via u_view), C2.zw -> motionUV
//   C0.x   -> roughness (>>8) & emissive (&0xFF), C0.yz -> RGBM blockLightRGB, C0.w&0xFF -> skyLight
// bridgeMeta ([[buffer(2)]]): x=expGain, y=hasC1, z=hasC0, w=hasMCEntity.
// All 5 public uniform ABIs (PP=48, Frame=368, Ext=592, Synth=64, Shadow=256) remain untouched.
fragment SynthGBufferOut mrtx_vv_gbuffer_bridge_frag(
    FullscreenOut in [[stage_in]],
    texture2d<uint> vvGbufC0 [[texture(0)]],
    texture2d<float> vvGbufC1 [[texture(1)]],
    texture2d<float> vvGbufC2 [[texture(2)]],
    texture2d<float> vvOpaqueDepth [[texture(3)]],
    texture2d<float> vvPostWaterDepth [[texture(4)]],
    texture2d<float> vvLitHDR [[texture(5)]],
    texture2d<uint> vvMCEntity [[texture(6)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXSynthGBufferUniforms &su [[buffer(0)]],
    constant float4x4 &u_view [[buffer(1)]],
    constant float4 &bridgeMeta [[buffer(2)]]
) {
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    // Exact integer texel reads prevent linear interpolation from corrupting packed C0 bitfields,
    // C1.a metalness/subsurface split at 0.5, or C2.xy octahedral wrap boundaries.
    uint2 c0Size = uint2(max(vvGbufC0.get_width(), 1u), max(vvGbufC0.get_height(), 1u));
    uint2 c1Size = uint2(max(vvGbufC1.get_width(), 1u), max(vvGbufC1.get_height(), 1u));
    uint2 c2Size = uint2(max(vvGbufC2.get_width(), 1u), max(vvGbufC2.get_height(), 1u));
    uint2 mcSize = uint2(max(vvMCEntity.get_width(), 1u), max(vvMCEntity.get_height(), 1u));

    uint2 c0Coord = uint2(min(uint(uvC.x * float(c0Size.x)), c0Size.x - 1u),
                          min(uint(uvC.y * float(c0Size.y)), c0Size.y - 1u));
    uint2 c1Coord = uint2(min(uint(uvC.x * float(c1Size.x)), c1Size.x - 1u),
                          min(uint(uvC.y * float(c1Size.y)), c1Size.y - 1u));
    uint2 c2Coord = uint2(min(uint(uvC.x * float(c2Size.x)), c2Size.x - 1u),
                          min(uint(uvC.y * float(c2Size.y)), c2Size.y - 1u));
    uint2 mcCoord = uint2(min(uint(uvC.x * float(mcSize.x)), mcSize.x - 1u),
                          min(uint(uvC.y * float(mcSize.y)), mcSize.y - 1u));

    bool hasC1 = (bridgeMeta.y > 0.5);
    bool hasC0 = (bridgeMeta.z > 0.5);
    bool hasMC = (bridgeMeta.w > 0.5);

    uint4  c0Px = vvGbufC0.read(c0Coord);
    float4 c1Px = hasC1 ? vvGbufC1.read(c1Coord) : vvLitHDR.sample(linSamp, uvC);
    float4 c2Raw = vvGbufC2.read(c2Coord);
    float2 octSafe = (isfinite(c2Raw.x) && isfinite(c2Raw.y)) ? clamp(c2Raw.xy, -1.0, 1.0) : float2(0.0, 1.0);
    float2 motSafe = (isfinite(c2Raw.z) && isfinite(c2Raw.w)) ? c2Raw.zw : float2(0.0, 0.0);
    float4 c2Px = float4(octSafe, motSafe);
    float4 c1Safe = float4(
        isfinite(c1Px.r) ? clamp(c1Px.r, 0.0, 4.0) : 0.0,
        isfinite(c1Px.g) ? clamp(c1Px.g, 0.0, 4.0) : 0.0,
        isfinite(c1Px.b) ? clamp(c1Px.b, 0.0, 4.0) : 0.0,
        isfinite(c1Px.a) ? clamp(c1Px.a, 0.0, 1.0) : 0.5
    );

    VVGBufferDecoded g = decodeVVGBuffer(c0Px, c1Safe, c2Px, u_view);

    float dOpaque = clamp(normalizeDepth(vvOpaqueDepth.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    float dPostW  = clamp(normalizeDepth(vvPostWaterDepth.sample(nearSamp, uvC).r, su.isDepthReversed), 0.0, 1.0);
    bool isSky = (dOpaque >= 0.9999);
    bool isWater = (!isSky && abs(dPostW - dOpaque) > 1e-6 && dPostW < dOpaque);
    float waterMask = isWater ? 1.0 : 0.0;

    // Exact unlit albedo from C1.rgb (never replaced with post-lit HDR when C1 is valid).
    float3 cleanAlbedo = g.albedo;

    // Exact decoded material & lighting channels from C0 + C1.a (with clean fallback if C0 missing).
    float roughness  = hasC0 ? clamp(g.roughness, 0.0, 1.0) : 0.5;
    float smoothness = isWater ? max(1.0 - roughness, 0.8) : clamp(1.0 - roughness, 0.0, 1.0);
    float emissive   = (!isSky && hasC0) ? clamp(g.emissive, 0.0, 1.0) : 0.0;
    float metallic   = hasC1 ? clamp(g.metalness, 0.0, 1.0) : 0.0;
    float subsurface = hasC1 ? clamp(g.subsurface, 0.0, 1.0) : 0.0;
    float sl         = isSky ? 1.0 : (hasC0 ? clamp(g.skyLight, 0.0, 1.0) : clamp(su.skyLightLevel, 0.1, 1.0));
    float blkMax     = max(g.blockLightRGB.r, max(g.blockLightRGB.g, g.blockLightRGB.b));
    float bl         = (!isSky && hasC0 && isfinite(blkMax)) ? clamp(blkMax, 0.0, 1.0) : 0.0;

    float4 lmOut;
    if (su.lightmapChannelsMode == 1) {
        // "gb" (SEUS-v11: .r=matID, .g=blockLight, .b=skyLight, .a=1.0)
        lmOut = float4(isSky ? 1.0 : 0.0, bl, sl, 1.0);
    } else if (su.lightmapChannelsMode == 2) {
        // "ba" (Complementary: .r=smoothness, .g=materialMask, .b=skyLightFactor, .a=1.0)
        lmOut = float4(smoothness, 0.0, sl, 1.0);
    } else if (su.lightmapChannelsMode == 3) {
        // "a"
        lmOut = float4(emissive, bl, waterMask, sl);
    } else {
        // "rg" (SEUS-Renewed: .r=blockLight, .g=skyLight, .b=emissive, .a=parallaxShadow)
        lmOut = float4(bl, sl, emissive, 1.0);
    }

    float wLenSq = dot(g.worldNormal, g.worldNormal);
    float3 worldN = (isSky || !isfinite(wLenSq) || wLenSq <= 1e-6)
        ? float3(0.0, 1.0, 0.0)
        : (g.worldNormal * rsqrt(wLenSq));
    float vLenSq = dot(g.viewNormal, g.viewNormal);
    float3 safeViewN = (isSky || !isfinite(vLenSq) || vLenSq <= 1e-6)
        ? float3(0.0, 0.0, -1.0)
        : (g.viewNormal * rsqrt(vLenSq));

    float4 normOut;
    if (su.normalEncodingMode == 3) {
        // SEUS-Renewed spheremap encoding on viewNormal (matches Common.inc DecodeNormal).
        float2 sp = mrtxEncodeSEUSSpheremap(safeViewN);
        normOut = float4(sp.x, sp.y, bl, 1.0);
    } else if (su.normalEncodingMode == 2) {
        float2 oct = mrtxEncodeOctahedral(worldN);
        normOut = float4(oct.x, oct.y, bl, 1.0);
    } else if (su.normalEncodingMode == 1) {
        normOut = float4(worldN * 0.5 + 0.5, 1.0);
    } else {
        normOut = float4(safeViewN * 0.5 + 0.5, 1.0);
    }

    // Pass-level mc_Entity tagging mapped to SEUS-Renewed-v1.0.1 composite2.fsh IDs:
    //   0=sky, 1=terrain (P06), 2=foliage/grass (P07), 5=entity (P08), 6=water (P42/P43).
    uint mcTag = hasMC ? vvMCEntity.read(mcCoord).r : 0u;
    float matId;
    if (isSky) {
        matId = 0.0;
    } else if (isWater || mcTag == 6u) {
        matId = 6.0;
    } else if (mcTag == 5u) {
        matId = 5.0;
    } else if (mcTag == 2u || subsurface > 0.05) {
        matId = 2.0;
    } else {
        matId = 1.0;
    }
    // SEUS-Renewed reads colortex3.g as water skyLight on water pixels and metallic on opaque land.
    float matGreen = isWater ? sl : metallic;
    float matIdNorm = (matId > 0.0) ? ((matId + 0.1) / 255.0) : 0.0;
    float4 matOut = float4(smoothness, matGreen, matIdNorm, 1.0);

    SynthGBufferOut out;
    out.outScene = float4(cleanAlbedo, 1.0);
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

// Vibrant Visuals X-Ray debug shader (v0.8.0).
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

// On-device G-Buffer debug view shader (Gate 1).
// mode (stored in u.exposure): 1=C0 Albedo, 2=C1 Lightmap, 3=C2 Normals, 4=C3 Material, 5=Linear Depth.
// u.vibrance > 0.5 indicates colortexTex holds a live target (otherwise outputs black).
// Uses PostProcessUniforms (48 B) unchanged so all ABIs remain untouched.
fragment float4 mrtx_gbuf_debug_view_frag(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortexTex [[texture(0)]],
    depth2d<float> worldDepth [[texture(1)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant PostProcessUniforms &u [[buffer(0)]]
) {
    int mode = int(u.exposure + 0.5);
    float2 uvC = clamp(in.uv, 0.0, 1.0);
    if (mode == 6) return float4(float3(colortexTex.sample(nearSamp, uvC).r), 1.0);
    if (mode == 5) {
        float dRaw = clamp(normalizeDepth(worldDepth.sample(nearSamp, uvC), u.isDepthReversed), 0.0, 1.0);
        if (dRaw >= 1.0) {
            return float4(1.0, 1.0, 1.0, 1.0);
        }
        float nearP = max(u.nearPlane, 0.001);
        float farP = max(u.farPlane, nearP + 0.1);
        // For RH perspective, -view.z = P[3][2] / (ndc.z + P[2][2]).
        // This also handles an infinite far plane. Compress only the display value.
        float zLin = u.vignetteSharpen < 0.0
            ? -u.vignetteSharpen / max((1.0 - dRaw) * 2.0 - (1.0 + u.fogIntensity), 1e-8)
            : linearizeDepth(dRaw, nearP, farP);
        float vis = saturate(log2(1.0 + max(zLin - nearP, 0.0)) / log2(1.0 + farP - nearP));
        return float4(vis, vis, vis, 1.0);
    }
    if (u.vibrance <= 0.5) {
        return float4(0.0, 0.0, 0.0, 1.0);
    }
    float3 c = colortexTex.sample(nearSamp, uvC).rgb;
    c = float3(
        isfinite(c.r) ? clamp(c.r, 0.0, 4.0) : 0.0,
        isfinite(c.g) ? clamp(c.g, 0.0, 4.0) : 0.0,
        isfinite(c.b) ? clamp(c.b, 0.0, 4.0) : 0.0
    );
    return float4(safeFinalRGB(c), 1.0);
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

// Phase 2B Plan B hardware depth merge: Depth32Float out = min(planBDepth, worldDepth)
// so sky stays at 1.0 and entities/mobs keep their depth from worldDepth.
struct PlanBDepthMergeOut {
    float depth [[depth(any)]];
};

fragment PlanBDepthMergeOut mrtx_planb_depth_hw_merge_fs(
    FullscreenOut in [[stage_in]],
    depth2d<float> planBDepthTex [[texture(0)]],
    depth2d<float> worldDepthTex [[texture(1)]],
    constant float &reverseWorld [[buffer(0)]],
    sampler depthSamp [[sampler(1)]]
) {
    float dPlanB = planBDepthTex.sample(depthSamp, in.uv);
    float dWorld = normalizeDepth(worldDepthTex.sample(depthSamp, in.uv), reverseWorld);
    PlanBDepthMergeOut out;
    out.depth = min(dPlanB, dWorld);
    return out;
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

// Phase 1A Plan B Standard RenderChunk draw uniforms (64 bytes, 16-byte aligned).
struct alignas(16) PlanBDrawUniforms {
    uint32_t mode;            // 0=Off, 1=Albedo, 2=Normals, 3=SunLit
    uint32_t isAlphaTest;     // non-zero enables alpha-test discard
    float alphaRef;           // alpha-test threshold
    float pad;                // 16-byte alignment padding
    float sunDirView[4];      // same space as sunPosition and the debug normal
    float sunColor[4];        // linear sun color
    float ambientColor[4];    // linear ambient color
};
static_assert(sizeof(PlanBDrawUniforms) == 64, "PlanBDrawUniforms must stay 64 bytes");
static_assert(alignof(PlanBDrawUniforms) == 16, "PlanBDrawUniforms must be 16-byte aligned");

// Phase 1A/1F Plan B Standard RenderChunk minimal G-buffer shader.
// Offsets verified against live iPad A16 metal_frame_dump.json (pass=3 draw=0,
// vertex offset=406944, fragment offset=407936, delta=992 B / 0x3E0):
//   - Non-instanced RenderChunk attributes (no vertex normals/tangents).
//   - Vertex _Global (992 B): u_view @ 0x030, u_modelViewProj @ 0x0B0,
//     u_modelView @ 0x0F0 (all column-major).
//   - Fragment textures: s_LightMapTexture @ texture(0) (16x16),
//     s_MatTexture @ texture(1) (1024x1024).
static const char *const kPlanBRenderChunkMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct PlanBRenderChunkIn {
    float4 a_color0 [[attribute(0)]];
    float3 a_position [[attribute(1)]];
    float2 a_texcoord0 [[attribute(2)]];
    float2 a_texcoord1 [[attribute(3)]];
};

struct PlanBRenderChunkOut {
    float4 position [[position]];
    float3 v_viewPos;
    float2 v_texcoord0;
    float2 v_lightmapUV;
    float4 v_color0;
};

// Bedrock Standard RenderChunk vertex _Global (992 B / 0x3E0).
// Live A16 pass=3 draw=0 (offset=406944) verified column-major matrices:
//   0x030..0x06F u_view, 0x0B0..0x0EF u_modelViewProj, 0x0F0..0x12F u_modelView.
struct PlanBRenderChunkVGlobal {
    float4 ViewPositionAndTime;   // 0x000 (16 B) — live: [0, 0, 0, time]
    float4 RenderChunkFogAlpha;   // 0x010 (16 B)
    float4 MeshContext;           // 0x020 (16 B)
    float4x4 u_view;              // 0x030 (64 B, 0x030..0x06F) — column-major orthonormal rot
    float4 SubPixelOffset;        // 0x070 (16 B)
    float4 FogColor;              // 0x080 (16 B)
    float4 FogAndDistanceControl; // 0x090 (16 B)
    float4 u_prevWorldPosOffset;  // 0x0A0 (16 B)
    float4x4 u_modelViewProj;     // 0x0B0 (64 B, 0x0B0..0x0EF) — column-major MVP
    float4x4 u_modelView;         // 0x0F0 (64 B, 0x0F0..0x12F) — column-major MV
    float4 u_viewRect;            // 0x130 (16 B)
    float4x4 u_model[4];          // 0x140 (256 B, 0x140..0x23F)
    float4 u_alphaRef4;           // 0x240 (16 B)
    float4x4 u_viewProj;          // 0x250 (64 B, 0x250..0x28F)
    float4x4 u_prevViewProj;      // 0x290 (64 B, 0x290..0x2CF)
    float4x4 u_invProj;           // 0x2D0 (64 B, 0x2D0..0x30F)
    float4x4 u_proj;              // 0x310 (64 B, 0x310..0x34F)
    float4x4 u_invViewProj;       // 0x350 (64 B, 0x350..0x38F)
    float4x4 u_invView;           // 0x390 (64 B, 0x390..0x3CF)
    float4 u_viewTexel;           // 0x3D0 (16 B, 0x3D0..0x3DF; total 0x3E0 = 992 B)
};

// Mirrors PlanBDrawUniforms (64 B) from MetalRTXShaders.h.
struct PlanBDrawUniforms {
    uint mode;              // 0=Off, 1=Albedo, 2=Normals, 3=SunLit
    uint isAlphaTest;       // non-zero enables alpha-test discard
    float alphaRef;
    float pad;
    float4 sunDirView;
    float4 sunColor;
    float4 ambientColor;
};

vertex PlanBRenderChunkOut planb_renderchunk_vs(
    PlanBRenderChunkIn in [[stage_in]],
    constant PlanBRenderChunkVGlobal &u [[buffer(0)]]
) {
    PlanBRenderChunkOut out;
    float4 localPos = float4(in.a_position, 1.0);
    // Use verified column-major u_modelViewProj directly (0x0B0).
    out.position = u.u_modelViewProj * localPos;

    out.v_viewPos = (u.u_modelView * localPos).xyz;

    // Bedrock 26.70 packs a per-vertex flag in bit 15 (0x8000 / +0.5) of
    // ushort2Normalized a_texcoord0. Decode BEFORE rasterizer interpolation using
    // step() instead of fract() so 0xffff (1.0) stays at 1.0 without wrapping to 0.0.
    out.v_texcoord0 = float2(uint2(round(in.a_texcoord0 * 65535.0f)) & uint2(32767u)) / 32768.0f;

    // Lightmap UV (a_texcoord1): live pass=3 vertices carry raw uint16 0..15.
    // Handle ushort2Normalized (0..15/65535), unnormalized (0..15), and 0..1.
    float2 lmUV = in.a_texcoord1;
    float lmMax = max(lmUV.x, lmUV.y);
    if (lmMax < 0.002) {
        lmUV = (lmUV * 65535.0 + 0.5) / 16.0;
    } else if (lmMax > 1.5) {
        lmUV = (lmUV + 0.5) / 16.0;
    }
    out.v_lightmapUV = clamp(lmUV, float2(0.03125), float2(0.96875));
    out.v_color0 = in.a_color0;
    return out;
}

fragment float4 planb_renderchunk_fs(
    PlanBRenderChunkOut in [[stage_in]],
    texture2d<float> s_LightMapTexture [[texture(0)]],
    texture2d<float> s_MatTexture [[texture(1)]],
    constant PlanBDrawUniforms &u [[buffer(0)]]
) {
    constexpr sampler atlasSamp(mag_filter::nearest, min_filter::nearest, mip_filter::linear, address::clamp_to_edge);
    // Evaluate derivatives before any alpha-test discard breaks the quad.
    float3 rawN = cross(dfdy(in.v_viewPos), dfdx(in.v_viewPos));
    float2 matUV = in.v_texcoord0;
    float4 matSample = s_MatTexture.sample(atlasSamp, matUV);
    if (u.alphaRef > 0.0 && matSample.a < u.alphaRef) {
        discard_fragment();
    }

    float4 albedo = matSample * in.v_color0;

    // Outward flat geometric normal in Metal top-left window coordinates (+y down):
    // cross(dfdy, dfdx) points outward on front-facing terrain quads; orient toward
    // the eye (-v_viewPos) so two-sided alpha-test cards remain properly lit.
    float lenSq = dot(rawN, rawN);
    float3 n = (isfinite(lenSq) && lenSq > 0.0)
        ? (rawN * rsqrt(lenSq))
        : float3(0.0, 1.0, 0.0);
    if (dot(n, -in.v_viewPos) < 0.0) {
        n = -n;
    }

    if (u.mode == 1u) {
        // Albedo
        return float4(albedo.rgb, albedo.a);
    }
    if (u.mode == 2u) {
        // Normals: n * 0.5 + 0.5
        return float4(clamp(n * 0.5 + 0.5, 0.0, 1.0), 1.0);
    }
    if (u.mode == 3u) {
        // SunLit: wrap diffuse + hemisphere ambient so vertical foliage/sides stay readable at noon.
        float3 sunDir = u.sunDirView.xyz;
        float sunLenSq = dot(sunDir, sunDir);
        float3 safeSunDir = (isfinite(sunLenSq) && sunLenSq > 1e-12)
            ? (sunDir * rsqrt(sunLenSq))
            : float3(0.0, 1.0, 0.0);
        float ndl = max(dot(n, safeSunDir), 0.0);
        float wrapNdl = max((dot(n, safeSunDir) + 0.35) / 1.35, 0.0);
        float hemi = 0.38 + 0.14 * (n.y * 0.5 + 0.5);
        float light = hemi + 0.52 * mix(wrapNdl, ndl, 0.65);
        float3 lit = albedo.rgb * light;
        return float4(clamp(lit, 0.0, 1.0), albedo.a);
    }
    return float4(clamp(albedo.rgb, 0.0, 1.0), albedo.a);
}
)MSL";

// Phase 2B internal Plan B 4-MRT G-buffer replay uniforms (32 bytes, 16-byte aligned).
// Does NOT modify any of the 6 locked public uniform structs (PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64).
struct alignas(16) PlanBGBufferUniforms {
    float alphaRef;
    uint32_t passKind;             // 0=Opaque, 1=AlphaTest/Foliage, 2=Water/Translucent
    int32_t lightmapChannelsMode;  // 0=rg, 1=gb, 2=ba, 3=a
    int32_t normalEncodingMode;    // 0=view_01, 1=world_01, 2=octahedral, 3=seus_spheremap
    float nearPlane;
    float farPlane;
    float isDepthReversed;
    float pad;
};
static_assert(sizeof(PlanBGBufferUniforms) == 32, "PlanBGBufferUniforms must stay 32 bytes");
static_assert(alignof(PlanBGBufferUniforms) == 16, "PlanBGBufferUniforms must be 16-byte aligned");

// Phase 2B dedicated 4-MRT Plan B G-buffer replay shader (runs after MRTX_SynthGBufferPrePass).
// Replays recorded Standard Bedrock 26.70 RenderChunk draws directly into the active pack's
// colortex0..3 (RGBA16Float) + dedicated Depth32Float buffer without mutating Bedrock's passes.
static const char *const kPlanBGBufferMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct PlanBGBufIn {
    float4 a_color0    [[attribute(0)]]; // UChar4Normalized @ offset 8
    float3 a_position  [[attribute(1)]]; // Half4 @ offset 0
    float2 a_texcoord0 [[attribute(2)]]; // UShort2Normalized @ offset 12
    float2 a_texcoord1 [[attribute(3)]]; // UShort2Normalized @ offset 16
};

struct PlanBGBufOut {
    float4 position    [[position]];
    float3 v_viewPos;
    float2 v_texcoord0;
    float2 v_lightmap;
    float4 v_color0;
    float3 v_invViewC0 [[flat]];
    float3 v_invViewC1 [[flat]];
    float3 v_invViewC2 [[flat]];
};

struct PlanBGBufFragOut {
    float4 outScene    [[color(0)]];
    float4 outLightmap [[color(1)]];
    float4 outNormal   [[color(2)]];
    float4 outMaterial [[color(3)]];
};

// Verified live iPad A16 pass=3 draw=0 vertex _Global (992 B / 0x3E0, column-major).
struct PlanBGBufVGlobal {
    float4 ViewPositionAndTime;   // 0x000
    float4 RenderChunkFogAlpha;   // 0x010
    float4 MeshContext;           // 0x020
    float4x4 u_view;              // 0x030
    float4 SubPixelOffset;        // 0x070
    float4 FogColor;              // 0x080
    float4 FogAndDistanceControl; // 0x090
    float4 u_prevWorldPosOffset;  // 0x0A0
    float4x4 u_modelViewProj;     // 0x0B0
    float4x4 u_modelView;         // 0x0F0
};

struct PlanBGBufferUniforms {
    float alphaRef;
    uint passKind;
    int lightmapChannelsMode;
    int normalEncodingMode;
    float nearPlane;
    float farPlane;
    float isDepthReversed;
    float pad;
};

static inline float planbLinearDepth(float rawD, float nearZ, float farZ) {
    float safeNear = max(nearZ, 0.005);
    float safeFar = max(farZ, safeNear + 1.0);
    return clamp((safeNear * safeFar) / max(safeFar - rawD * (safeFar - safeNear), 1e-5), safeNear, safeFar);
}

static inline float2 planbEncodeOctahedral(float3 n) {
    float sum = abs(n.x) + abs(n.y) + abs(n.z);
    float3 p = (sum > 1e-6) ? (n / sum) : float3(0.0, 0.0, 1.0);
    float2 enc = (p.z >= 0.0) ? p.xy : ((1.0 - abs(p.yx)) * select(float2(-1.0), float2(1.0), p.xy >= 0.0));
    return clamp(enc * 0.5 + 0.5, 0.0, 1.0);
}

static inline float2 planbEncodeSEUSSpheremap(float3 n) {
    float p = sqrt(max(n.z * 8.0 + 8.0, 1e-4));
    return clamp(n.xy / p + 0.5, 0.0, 1.0);
}

vertex PlanBGBufOut planb_gbuffer_vs(
    PlanBGBufIn in [[stage_in]],
    constant PlanBGBufVGlobal &u [[buffer(0)]]
) {
    PlanBGBufOut out;
    float4 localPos = float4(in.a_position, 1.0);
    out.position = u.u_modelViewProj * localPos;
    out.v_viewPos = (u.u_modelView * localPos).xyz;

    // Decode bit-15 flagged ushort2Normalized a_texcoord0 with 0xffff wrap guard.
    out.v_texcoord0 = float2(uint2(round(in.a_texcoord0 * 65535.0f)) & uint2(32767u)) / 32768.0f;

    // Decode a_texcoord1 (blockLight, skyLight) to [0, 1] across 0..15 / 0..240 ushort2Normalized, int, and norm.
    float2 lm = in.a_texcoord1;
    float lmMax = max(lm.x, lm.y);
    if (lmMax > 0.0 && lmMax < 15.5 / 65535.0) {
        lm *= (65535.0 / 15.0);
    } else if (lmMax >= 15.5 / 65535.0 && lmMax < 240.5 / 65535.0) {
        lm *= (65535.0 / 240.0);
    } else if (lmMax > 1.001) {
        lm /= (lmMax > 15.5 ? 240.0 : 15.0);
    }
    out.v_lightmap = clamp(lm, float2(0.0), float2(1.0));
    out.v_color0 = in.a_color0;

    // Columns of transpose(R) = rows of column-major orthonormal u_view.
    out.v_invViewC0 = float3(u.u_view[0].x, u.u_view[1].x, u.u_view[2].x);
    out.v_invViewC1 = float3(u.u_view[0].y, u.u_view[1].y, u.u_view[2].y);
    out.v_invViewC2 = float3(u.u_view[0].z, u.u_view[1].z, u.u_view[2].z);
    return out;
}

fragment PlanBGBufFragOut planb_gbuffer_fs(
    PlanBGBufOut in [[stage_in]],
    texture2d<float> s_LightMapTexture [[texture(0)]],
    texture2d<float> s_MatTexture [[texture(1)]],
    texture2d<float> preWaterDepthTex [[texture(2)]],
    depth2d<float> worldDepthTex [[texture(3)]],
    constant PlanBGBufferUniforms &u [[buffer(0)]]
) {
    constexpr sampler atlasSamp(mag_filter::nearest, min_filter::nearest, mip_filter::linear, address::clamp_to_edge);
    // Derivatives must execute in a complete fragment quad before any discard.
    float3 rawViewN = cross(dfdy(in.v_viewPos), dfdx(in.v_viewPos));
    float4 matSample = s_MatTexture.sample(atlasSamp, in.v_texcoord0);
    if (u.alphaRef > 0.0 && matSample.a < u.alphaRef) {
        discard_fragment();
    }

    // Preserve entities/mobs/hand rendered in front of terrain/water by MRTX_SynthGBufferPrePass.
    // Opaque/AlphaTest read pre-water snapshot so underwater terrain is never discarded by P10 water depth.
    if (u.isDepthReversed < 0.5) {
        float refD = 1.0;
        if (u.passKind != 2u) {
            uint w = max(preWaterDepthTex.get_width(), 1u);
            uint h = max(preWaterDepthTex.get_height(), 1u);
            uint2 coord = uint2(min(uint(max(in.position.x, 0.0)), w - 1u),
                                min(uint(max(in.position.y, 0.0)), h - 1u));
            refD = preWaterDepthTex.read(coord).r;
        } else {
            uint w = max(worldDepthTex.get_width(), 1u);
            uint h = max(worldDepthTex.get_height(), 1u);
            uint2 coord = uint2(min(uint(max(in.position.x, 0.0)), w - 1u),
                                min(uint(max(in.position.y, 0.0)), h - 1u));
            refD = worldDepthTex.read(coord);
        }
        if (refD < 0.99999) {
            float refZ = planbLinearDepth(refD, u.nearPlane, u.farPlane);
            float fragZ = planbLinearDepth(in.position.z, u.nearPlane, u.farPlane);
            if (refZ + 0.20 < fragZ) {
                discard_fragment();
            }
        }
    }

    // Out0 (colortex0): matches MRTX_SynthGBufferPrePass gamma/sRGB-encoded color space.
    float3 albedoRGB = matSample.rgb * in.v_color0.rgb;
    float albedoA = clamp(matSample.a, 0.0, 1.0);

    // Out1 (colortex1): true vertex (blockLight, skyLight) encoded per gbufferContract.lm.
    float bl = clamp(in.v_lightmap.x, 0.0, 1.0);
    float sl = clamp(in.v_lightmap.y, 0.0, 1.0);
    bool isWater = (u.passKind == 2u);
    float emissive = (!isWater && bl > 0.85) ? clamp((bl - 0.85) / 0.15, 0.0, 1.0) : 0.0;

    float4 lmOut;
    if (u.lightmapChannelsMode == 1) {
        lmOut = float4(0.0, bl, sl, 1.0);
    } else if (u.lightmapChannelsMode == 2) {
        lmOut = float4(isWater ? 0.8 : 0.0, 0.0, sl, 1.0);
    } else if (u.lightmapChannelsMode == 3) {
        lmOut = float4(emissive, bl, isWater ? 1.0 : 0.0, sl);
    } else {
        lmOut = float4(bl, sl, emissive, 1.0);
    }

    // Out2 (colortex2): outward eye-facing view-space normal in Metal top-left window coords.
    float vLenSq = dot(rawViewN, rawViewN);
    float3 safeViewN = (isfinite(vLenSq) && vLenSq > 0.0)
        ? (rawViewN * rsqrt(vLenSq))
        : float3(0.0, 0.0, 1.0);
    if (dot(safeViewN, -in.v_viewPos) < 0.0) {
        safeViewN = -safeViewN;
    }

    float3 rawWorldN = in.v_invViewC0 * safeViewN.x +
                       in.v_invViewC1 * safeViewN.y +
                       in.v_invViewC2 * safeViewN.z;
    float wLenSq = dot(rawWorldN, rawWorldN);
    float3 safeWorldN = (isfinite(wLenSq) && wLenSq > 1e-12)
        ? (rawWorldN * rsqrt(wLenSq))
        : float3(0.0, 1.0, 0.0);

    float4 normOut;
    if (u.normalEncodingMode == 3) {
        float2 sp = planbEncodeSEUSSpheremap(safeViewN);
        normOut = float4(sp.x, sp.y, bl, 1.0);
    } else if (u.normalEncodingMode == 2) {
        float2 oct = planbEncodeOctahedral(safeWorldN);
        normOut = float4(oct.x, oct.y, bl, 1.0);
    } else if (u.normalEncodingMode == 1) {
        normOut = float4(safeWorldN * 0.5 + 0.5, 1.0);
    } else {
        normOut = float4(safeViewN * 0.5 + 0.5, 1.0);
    }

    // Out3 (colortex3): 1=terrain, 2=foliage/alpha-test, 6=water (matching mrtx_vv_gbuffer_bridge_frag).
    float matId = isWater ? 6.0 : ((u.passKind == 1u) ? 2.0 : 1.0);
    float smoothness = isWater ? 0.8 : ((emissive > 0.1) ? 0.25 : 0.0);
    float matGreen = isWater ? sl : 0.0;
    float matIdNorm = (matId + 0.1) / 255.0;
    float4 matOut = float4(smoothness, matGreen, matIdNorm, 1.0);

    PlanBGBufFragOut out;
    out.outScene = float4(albedoRGB, albedoA);
    out.outLightmap = lmOut;
    out.outNormal = normOut;
    out.outMaterial = matOut;
    return out;
}
)MSL";

} // namespace metalrtx

#endif /* METALRTX_SHADERS_H */
