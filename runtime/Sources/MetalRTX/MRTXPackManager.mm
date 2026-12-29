// MRTXPackManager.mm — Universal Native Metal `.mclpack` Loader, 8-Target MRT Ping-Pong Pool,
// Native 2D/3D LUT Loader, 16-Slot MRT Pool, Async Compiler & Bundled MetalRTX_Cinema v2.1.0 (v0.8.0).
//
// Strictly ARC-safe, zero non-trivial C++ global constructors, zero UI-thread stalls,
// sandbox-relative paths via NSSearchPathForDirectoriesInDomains only.

#import "MRTXPackManager.h"
#import "MetalRTXMenu.h"
#import "MetalRTXShaders.h"
#include "MetalRTXPlanBPipeline.h"

#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <os/lock.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

@implementation MRTXGBufferContract
@end

@implementation MRTXLUTInfo
@end

@implementation MRTXPackOption
@end

@implementation MRTXPackInfo
@end

@implementation MRTXCompiledPass
- (instancetype)init {
    self = [super init];
    if (self) {
        _stage = @"composite";
        _vertexFunctionName = @"mrtx_fullscreen_vs";
        _vertexLayout = @"fullscreen";
        _vertexInputSlots = @[];
        _scale = 1.0f;
        _outputPixelFormat = MTLPixelFormatRGBA16Float;
        _blendSrcRGB = MTLBlendFactorSourceAlpha;
        _blendDstRGB = MTLBlendFactorOneMinusSourceAlpha;
        _blendSrcAlpha = MTLBlendFactorOne;
        _blendDstAlpha = MTLBlendFactorOneMinusSourceAlpha;
        _cullMode = MTLCullModeNone;
    }
    return self;
}
@end

@implementation MRTXCompiledPack
- (instancetype)init {
    self = [super init];
    if (self) {
        for (int i = 0; i < 16; ++i) {
            colortexFormats[i] = MTLPixelFormatRGBA16Float;
            colortexClearColors[i] = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
        }
        _colortexClearMask = 0xFFFFu;
        _geometryPasses = @[];
        _shadowResolution = 2048;
        _shadowDistance = 128.0f;
        _sunPathRotation = 0.0f;
    }
    return self;
}

- (MTLPixelFormat)colortexFormatAtSlot:(NSInteger)slot {
    if (slot < 0 || slot >= 16) return MTLPixelFormatRGBA16Float;
    return colortexFormats[slot];
}

- (MTLClearColor)colortexClearColorAtSlot:(NSInteger)slot {
    if (slot < 0 || slot >= 16) return MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
    return colortexClearColors[slot];
}
@end

// ---------------------------------------------------------------------------
// Reference Native Pack: MetalRTX_Cinema.mclpack v2.1.0
// ---------------------------------------------------------------------------

static NSString *const kRefPackId         = @"MetalRTX_Cinema";
static NSString *const kRefPackFolderName = @"MetalRTX_Cinema.mclpack";
static NSString *const kRefPackVersion    = @"2.1.0";

static const char *const kRefCinemaManifestJSON = R"JSON({
  "name": "MetalRTX Cinema",
  "author": "MetalRTX",
  "version": "2.1.0",
  "format_version": 1,
  "type": "native_metal",
  "profiles": {
    "Low": {
      "ssao_taps": 4,
      "godray_taps": 0,
      "water_fx_enabled": false,
      "bloom_strength": 0.22,
      "exposure": 1.05,
      "shadow_depth": 0.38,
      "water_reflect": 0.0,
      "god_rays": 0.0,
      "fog_density": 0.30,
      "vibrance": 0.20
    },
    "Medium": {
      "ssao_taps": 8,
      "godray_taps": 8,
      "water_fx_enabled": true,
      "bloom_strength": 0.34,
      "exposure": 1.07,
      "shadow_depth": 0.48,
      "water_reflect": 0.58,
      "god_rays": 0.38,
      "fog_density": 0.38,
      "vibrance": 0.24
    },
    "High": {
      "ssao_taps": 12,
      "godray_taps": 12,
      "water_fx_enabled": true,
      "bloom_strength": 0.42,
      "exposure": 1.08,
      "shadow_depth": 0.55,
      "water_reflect": 0.72,
      "god_rays": 0.52,
      "fog_density": 0.42,
      "vibrance": 0.28
    },
    "Ultra": {
      "ssao_taps": 16,
      "godray_taps": 16,
      "water_fx_enabled": true,
      "bloom_strength": 0.56,
      "exposure": 1.10,
      "shadow_depth": 0.68,
      "water_reflect": 0.86,
      "god_rays": 0.68,
      "fog_density": 0.50,
      "vibrance": 0.32
    }
  },
  "options": [
    {
      "id": "ssao_taps",
      "label": "SSAO Taps",
      "category": "Quality",
      "type": "int",
      "default": 12,
      "min": 4,
      "max": 16,
      "step": 4,
      "hidden": true,
      "binding": "constant",
      "slot": 0
    },
    {
      "id": "godray_taps",
      "label": "God Ray Samples",
      "category": "Quality",
      "type": "int",
      "default": 12,
      "min": 0,
      "max": 16,
      "step": 4,
      "hidden": true,
      "binding": "constant",
      "slot": 1
    },
    {
      "id": "water_fx_enabled",
      "label": "Water Reflections",
      "category": "Quality",
      "type": "bool",
      "default": true,
      "hidden": true,
      "binding": "constant",
      "slot": 2
    },
    {
      "id": "exposure",
      "label": "Exposure",
      "category": "Color",
      "type": "float",
      "default": 1.08,
      "min": 0.5,
      "max": 1.8,
      "step": 0.01,
      "binding": "uniform",
      "slot": 0
    },
    {
      "id": "shadow_depth",
      "label": "Shadow Depth",
      "category": "Lighting",
      "type": "float",
      "default": 0.55,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 1
    },
    {
      "id": "water_reflect",
      "label": "Water Reflections",
      "category": "Water",
      "type": "float",
      "default": 0.72,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 2
    },
    {
      "id": "god_rays",
      "label": "God Rays",
      "category": "Atmosphere",
      "type": "float",
      "default": 0.52,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 3
    },
    {
      "id": "fog_density",
      "label": "Atmospheric Fog",
      "category": "Atmosphere",
      "type": "float",
      "default": 0.42,
      "min": 0.0,
      "max": 1.5,
      "step": 0.01,
      "binding": "uniform",
      "slot": 4
    },
    {
      "id": "vibrance",
      "label": "Vibrance",
      "category": "Color",
      "type": "float",
      "default": 0.28,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 5
    },
    {
      "id": "bloom_strength",
      "label": "Bloom Strength",
      "category": "Atmosphere",
      "type": "float",
      "default": 0.42,
      "min": 0.0,
      "max": 1.5,
      "step": 0.01,
      "hidden": true,
      "binding": "uniform",
      "slot": 6
    }
  ],
  "passes": [
    {
      "name": "bloom_extract",
      "shader_file": "shaders.metal",
      "fragment_function": "cinema_bloom_extract_fs",
      "scale": 0.5,
      "inputs": ["colortex0", "depthtex0"],
      "output": "bloom_half",
      "pixel_format": "rgba16f",
      "is_final": false
    },
    {
      "name": "bloom_blur",
      "shader_file": "shaders.metal",
      "fragment_function": "cinema_bloom_blur_fs",
      "scale": 0.5,
      "inputs": ["bloom_half"],
      "output": "bloom_blurred",
      "pixel_format": "rgba16f",
      "is_final": false
    },
    {
      "name": "ssao_godrays",
      "shader_file": "shaders.metal",
      "fragment_function": "cinema_ssao_godrays_fs",
      "scale": 0.5,
      "inputs": ["colortex0", "colortex1", "depthtex0"],
      "output": "fx_half",
      "pixel_format": "rgba16f",
      "is_final": false
    },
    {
      "name": "cinema_composite",
      "shader_file": "shaders.metal",
      "fragment_function": "cinema_composite_fs",
      "scale": 1.0,
      "inputs": ["colortex0", "colortex1", "depthtex0", "depthtex1", "bloom_blurred", "fx_half"],
      "output": "final",
      "pixel_format": "bgra8",
      "is_final": true
    }
  ]
})JSON";

static const char *const kRefCinemaShadersMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

// Compile-time specialization driven by manifest profile (Low / Medium / High / Ultra).
constant int kSSAOTaps [[function_constant(0)]];
constant int kGodRayTaps [[function_constant(1)]];
constant bool kWaterFXEnabled [[function_constant(2)]];

struct MRTXFrameUniforms {
    float2 resolution;
    float2 invResolution;
    float renderScale;
    float frameTimeCounter;
    uint frameIndex;
    float nearPlane;
    float farPlane;
    float isReversedZ;
    float2 _pad0;
    float4 skyColor;
    float4 fogColor;
    float4x4 viewProj;
    float4x4 invViewProj;
    float4 cameraPosition;
    float4 sunDirection;
    float customParams[32];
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
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

static inline float3 safeRGB(float3 c) {
    float r = isfinite(c.r) ? c.r : 0.0;
    float g = isfinite(c.g) ? c.g : 0.0;
    float b = isfinite(c.b) ? c.b : 0.0;
    return clamp(float3(r, g, b), 0.0, 1.0);
}

static inline float3 safeNormalize(float3 v, float3 fallback) {
    float lenSq = dot(v, v);
    return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
}

static inline float3 srgbToLinear(float3 c) {
    c = max(c, 0.0);
    float3 lo = c / 12.92;
    float3 hi = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
    return select(hi, lo, c <= 0.04045);
}

static inline float3 linearToSrgb(float3 c) {
    c = clamp(c, 0.0, 1.0);
    float3 lo = c * 12.92;
    float3 hi = 1.055 * pow(max(c, float3(0.0)), float3(1.0 / 2.4)) - 0.055;
    return select(hi, lo, c <= 0.0031308);
}

static inline float luma(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

static inline float normDepth(float rawD, float isRev) {
    float d = clamp(rawD, 0.0, 1.0);
    return (isRev > 0.5) ? (1.0 - d) : d;
}

static inline float linearDepth(float nd, float nearP, float farP) {
    float safeNear = max(nearP, 0.005);
    float safeFar = max(farP, safeNear + 1.0);
    // Standard-Z [0,1] perspective depth matching RenderDragon (near = 0.025).
    return clamp(safeNear / max(1.0 - nd, 1e-6), safeNear, safeFar);
}

// True sky in Depth32Float is 1.0 (at near = 0.025, 50 blocks is already much closer to 1.0).
constant float kSkyDepthThreshold = 0.999995;

static inline float3 reconstructViewPos(float2 uv, float rawD, constant MRTXFrameUniforms &u) {
    float nd = normDepth(rawD, u.isReversedZ);
    float z = linearDepth(nd, u.nearPlane, u.farPlane);
    float aspect = max(u.resolution.x, 1.0) / max(u.resolution.y, 1.0);
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    const float tanHalfFov = 0.7002075; // 70 deg vertical FOV
    return float3(ndc.x * tanHalfFov * aspect * z, ndc.y * tanHalfFov * z, z);
}

// Reconstruct crisp view-space normal using 4-tap depth cross (closer derivative avoids silhouette halos).
static inline float3 reconstructNormal(float2 uv, float rawDC, depth2d<float> depthtex0, sampler nearSamp, constant MRTXFrameUniforms &u) {
    float2 t = max(u.invResolution, float2(1e-5));
    float3 pC = reconstructViewPos(uv, rawDC, u);
    float3 pL = reconstructViewPos(clamp(uv + float2(-t.x, 0.0), 0.0, 1.0), depthtex0.sample(nearSamp, clamp(uv + float2(-t.x, 0.0), 0.0, 1.0)), u);
    float3 pR = reconstructViewPos(clamp(uv + float2( t.x, 0.0), 0.0, 1.0), depthtex0.sample(nearSamp, clamp(uv + float2( t.x, 0.0), 0.0, 1.0)), u);
    float3 pU = reconstructViewPos(clamp(uv + float2(0.0, -t.y), 0.0, 1.0), depthtex0.sample(nearSamp, clamp(uv + float2(0.0, -t.y), 0.0, 1.0)), u);
    float3 pD = reconstructViewPos(clamp(uv + float2(0.0,  t.y), 0.0, 1.0), depthtex0.sample(nearSamp, clamp(uv + float2(0.0,  t.y), 0.0, 1.0)), u);

    float3 dX = (abs(pR.z - pC.z) < abs(pC.z - pL.z)) ? (pR - pC) : (pC - pL);
    float3 dY = (abs(pD.z - pC.z) < abs(pC.z - pU.z)) ? (pD - pC) : (pC - pU);
    // Right-handed view space (+X right, +Y up, +Z away from camera):
    // cross(dX, dY) yields upward normals on ground (+Y) and camera-facing normals on walls (-Z).
    return safeNormalize(cross(dX, dY), float3(0.0, 1.0, 0.0));
}

// Interleaved gradient noise (fast, alias-free temporal/spatial rotation).
static inline float interleavedGradientNoise(float2 posPx) {
    return fract(52.9829189 * fract(dot(posPx, float2(0.06711056, 0.00583715))));
}

// Smooth 2D value noise for animated dual-octave water FBM waves.
static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static inline float waterHeightFBM(float2 p, float t) {
    float h = 0.0;
    h += valueNoise(p * 1.10 + float2( t * 0.48,  t * 0.24)) * 0.52;
    h += valueNoise(p * 2.35 + float2(-t * 0.62,  t * 0.35)) * 0.30;
    h += valueNoise(p * 4.70 + float2( t * 0.85, -t * 0.54)) * 0.18;
    return h;
}

// Lifted-toe ACES Filmic tonemapper: rich warm highlights + zero crushed blacks.
static inline float3 cinemaACES(float3 x) {
    x = max(x, 0.0);
    // Gentle lifted shadow toe prevents dirt/caves from crushing to pure black.
    float3 lifted = x + 0.012 * (1.0 - exp(-x * 8.0));
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    float3 mapped = (lifted * (a * lifted + b)) / max(lifted * (c * lifted + d) + e, float3(1e-4));
    // Soft blend with linear-shoulder curve keeps dark foliage/wood natural and readable.
    float3 soft = x / max(1.0 + x * 0.55, float3(1e-4));
    float3 out = mix(soft, mapped, 0.58);
    // Slight highlight desaturation prevents neon clipping.
    float peak = max(out.r, max(out.g, out.b));
    float desat = smoothstep(0.72, 1.08, peak) * 0.16;
    return clamp(mix(out, float3(luma(out)), desat), 0.0, 1.0);
}

static inline float3 vibranceLinear(float3 c, float amount) {
    float l = max(luma(c), 1e-5);
    float mx = max(c.r, max(c.g, c.b));
    float mn = min(c.r, min(c.g, c.b));
    float sat = clamp((mx - mn) / max(mx, 1e-4), 0.0, 1.0);
    float guard = smoothstep(0.015, 0.16, l);
    return max(mix(float3(l), c, 1.0 + amount * (1.0 - sat * sat) * guard), 0.0);
}

// Pass 1: Extract bright highlights (sun, clouds, torches, lava) at half res.
fragment float4 cinema_bloom_extract_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortex0 [[texture(0)]],
    depth2d<float> depthtex0 [[texture(1)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float2 o = max(u.invResolution, float2(1e-5)) * 0.75;
    float3 c = (
        srgbToLinear(colortex0.sample(linSamp, clamp(in.uv + float2(-o.x, -o.y), 0.0, 1.0)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, clamp(in.uv + float2( o.x, -o.y), 0.0, 1.0)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, clamp(in.uv + float2(-o.x,  o.y), 0.0, 1.0)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, clamp(in.uv + float2( o.x,  o.y), 0.0, 1.0)).rgb)
    ) * 0.25;

    float d = normDepth(depthtex0.sample(nearSamp, in.uv), u.isReversedZ);
    bool isSky = (d >= kSkyDepthThreshold);
    float thr = isSky ? 0.78 : 0.60;
    float knee = 0.26;
    float br = max(c.r, max(c.g, c.b));
    float soft = clamp(br - thr + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / max(4.0 * knee, 1e-5);
    float contrib = max(soft, br - thr) / max(br, 1e-5);
    float3 bright = c * contrib * (isSky ? 0.72 : 1.05);
    return float4(clamp(bright, 0.0, 3.2), 1.0);
}

// Pass 2: Soft tent blur at half res.
fragment float4 cinema_bloom_blur_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> bloomHalf [[texture(0)]],
    sampler linSamp [[sampler(0)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float2 t = max(u.invResolution, float2(1e-5)) * 2.75;
    float3 sum = bloomHalf.sample(linSamp, in.uv).rgb * 4.0;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2(-t.x, -t.y), 0.0, 1.0)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2( t.x, -t.y), 0.0, 1.0)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2(-t.x,  t.y), 0.0, 1.0)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2( t.x,  t.y), 0.0, 1.0)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2(-t.x * 2.0, 0.0), 0.0, 1.0)).rgb;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2( t.x * 2.0, 0.0), 0.0, 1.0)).rgb;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2( 0.0, -t.y * 2.0), 0.0, 1.0)).rgb;
    sum += bloomHalf.sample(linSamp, clamp(in.uv + float2( 0.0,  t.y * 2.0), 0.0, 1.0)).rgb;
    return float4(clamp(sum * (1.0 / 16.0), 0.0, 3.2), 1.0);
}

// Pass 3 (Half-res): Interleaved-gradient-noise rotated-kernel SSAO (.r)
//                    + radial volumetric sun shafts / god rays (.gba).
fragment float4 cinema_ssao_godrays_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortex0 [[texture(0)]],
    texture2d<float> colortex1 [[texture(1)]],
    depth2d<float> depthtex0 [[texture(2)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float rawD = depthtex0.sample(nearSamp, in.uv);
    float nd = normDepth(rawD, u.isReversedZ);
    bool isSky = (nd >= kSkyDepthThreshold);

    float ao = 1.0;
    int ssaoN = max(kSSAOTaps, 4);
    if (!isSky && ssaoN > 0) {
        float3 pC = reconstructViewPos(in.uv, rawD, u);
        float3 nC = reconstructNormal(in.uv, rawD, depthtex0, nearSamp, u);
        float viewZ = pC.z;

        float2 pxPos = in.uv * max(u.resolution, float2(1.0));
        float angle = interleavedGradientNoise(pxPos) * 6.2831853;
        float ca = cos(angle);
        float sa = sin(angle);
        float2x2 rot = float2x2(ca, -sa, sa, ca);

        float radiusPx = clamp(28.0 / max(viewZ * 0.22, 0.45), 3.0, 20.0);
        float radiusWorld = clamp(0.45 + viewZ * 0.025, 0.45, 2.2);
        // Grazing-angle normal bias eliminates Depth32Float self-occlusion triangles on flat/sloped sand.
        float bias = max(0.05, 0.02 * viewZ);
        float occ = 0.0;
        float invN = 1.0 / max(float(ssaoN), 1.0);
        for (int i = 0; i < ssaoN; ++i) {
            float fi = (float(i) + 0.5) * invN;
            float theta = fi * 6.2831853 * 2.0;
            float ring = sqrt(fi);
            float2 dir = rot * (float2(cos(theta), sin(theta)) * ring);
            float2 suv = clamp(in.uv + dir * radiusPx * max(u.invResolution, float2(1e-5)), 0.0, 1.0);
            float sd = depthtex0.sample(nearSamp, suv);
            float snd = normDepth(sd, u.isReversedZ);
            if (snd >= kSkyDepthThreshold) continue;

            float3 pS = reconstructViewPos(suv, sd, u);
            float3 delta = pS - pC;
            float dist = length(delta);
            if (dist < 1e-4) continue;

            float dz = pC.z - pS.z;
            float sampleDepthDiff = dz - bias;
            if (sampleDepthDiff <= 0.0) continue;

            // Smooth depth-discontinuity range check avoids dark halos and flat-surface triangles.
            float rangeCheck = smoothstep(0.0, 1.0, radiusWorld / max(abs(dz), radiusWorld * 0.25)) *
                               smoothstep(3.2, 0.25, abs(dz));
            float ndotd = dot(nC, delta / max(dist, 1e-4));
            float hemi = smoothstep(0.14, 0.72, ndotd);
            occ += hemi * rangeCheck;
        }
        ao = clamp(1.0 - (occ * invN) * 1.40, 0.26, 1.0);
        // Smooth distance fade toward horizon so distant terrain stays clean.
        ao = mix(1.0, ao, smoothstep(140.0, 18.0, viewZ));
    }

    // Radial screen-space volumetric sun shafts (compiled out cleanly on Low when kGodRayTaps == 0).
    float3 rays = float3(0.0);
    if (kGodRayTaps > 0) {
        // Warm elevated sun position anchored cleanly in upper sky quadrant.
        float2 sunUV = float2(0.72, 0.22);
        float2 deltaUV = (sunUV - in.uv) / max(float(kGodRayTaps), 1.0);
        deltaUV *= 0.68;
        float jitter = interleavedGradientNoise(in.uv * max(u.resolution, float2(1.0)) + 17.3);
        float2 sUV = in.uv + deltaUV * jitter;

        float decay = 1.0;
        float accum = 0.0;
        for (int i = 0; i < kGodRayTaps; ++i) {
            sUV += deltaUV;
            float2 cuv = clamp(sUV, 0.0, 1.0);
            float sd = normDepth(depthtex0.sample(nearSamp, cuv), u.isReversedZ);
            if (sd >= kSkyDepthThreshold) {
                float3 skyC = srgbToLinear(colortex0.sample(linSamp, cuv).rgb);
                float lum = clamp(luma(skyC), 0.0, 1.5);
                accum += lum * decay;
            }
            decay *= 0.87;
        }
        accum /= max(float(kGodRayTaps), 1.0);
        float sunDist = length(in.uv - sunUV);
        // Tightened sun-disc radial falloff keeps shafts focused around the sun without forest haze wash.
        float radial = exp(-pow(max(sunDist * 3.6, 0.0), 2.1));
        float3 shaftTint = float3(1.0, 0.85, 0.58);
        rays = shaftTint * clamp(accum * radial * 1.15, 0.0, 0.90);
    }

    return float4(ao, rays.r, rays.g, rays.b);
}

// Pass 4 (Full-res final composite):
//   - Bilateral SSAO upsample + warm sun / cool ambient split lighting
//   - Dual-path animated reflective water (depth-mask + chroma/normal fallback)
//   - Rayleigh/Mie sky gradient, golden sun halo, volumetric god rays, atmospheric haze
//   - Bloom + lifted-toe ACES filmic + clean vibrance + NaN-safe sRGB output
fragment float4 cinema_composite_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortex0 [[texture(0)]],
    texture2d<float> colortex1 [[texture(1)]],
    depth2d<float> depthtex0 [[texture(2)]],
    texture2d<float> depthtex1 [[texture(3)]],
    texture2d<float> bloomTex [[texture(4)]],
    texture2d<float> fxHalfTex [[texture(5)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float exposure      = clamp(u.customParams[0], 0.5, 1.8);
    float shadowDepth   = clamp(u.customParams[1], 0.0, 1.0);
    float waterReflect  = clamp(u.customParams[2], 0.0, 1.0);
    float godRaysAmt    = clamp(u.customParams[3], 0.0, 1.0);
    float fogDensity    = clamp(u.customParams[4], 0.0, 1.5);
    float vibrance      = clamp(u.customParams[5], 0.0, 1.0);
    float bloomStrength = clamp(u.customParams[6], 0.0, 1.5);

    float rawD0 = depthtex0.sample(nearSamp, in.uv);
    float rawD1 = depthtex1.sample(nearSamp, in.uv).r;
    float nd0 = normDepth(rawD0, u.isReversedZ);
    float nd1 = normDepth(rawD1, u.isReversedZ);
    bool isSky = (nd0 >= kSkyDepthThreshold);

    float viewZ = linearDepth(nd0, u.nearPlane, u.farPlane);
    float opaqueZ = linearDepth(nd1, u.nearPlane, u.farPlane);
    float3 src = srgbToLinear(colortex0.sample(linSamp, in.uv).rgb);

    // Crisp reconstructed normal (4-tap depth cross prevents edge halos across blocks).
    float3 normal = isSky ? float3(0.0, 0.0, 1.0) : reconstructNormal(in.uv, rawD0, depthtex0, nearSamp, u);
    float4 nw = colortex1.sample(linSamp, in.uv);

    // Bilateral edge-aware upsample of half-res SSAO (.r) & volumetric god rays (.gba).
    float2 ht = max(u.invResolution * 2.0, float2(1e-5));
    float2 offsets[4] = {
        float2(-ht.x, 0.0), float2(ht.x, 0.0),
        float2(0.0, -ht.y), float2(0.0, ht.y)
    };
    float aoSum = fxHalfTex.sample(linSamp, in.uv).r;
    float3 raySum = fxHalfTex.sample(linSamp, in.uv).gba;
    float wSum = 1.0;
    if (!isSky) {
        for (int i = 0; i < 4; ++i) {
            float2 suv = clamp(in.uv + offsets[i], 0.0, 1.0);
            float sZ = linearDepth(normDepth(depthtex0.sample(nearSamp, suv), u.isReversedZ), u.nearPlane, u.farPlane);
            float w = exp(-abs(sZ - viewZ) * 0.45);
            float4 fxS = fxHalfTex.sample(linSamp, suv);
            aoSum += fxS.r * w;
            raySum += fxS.gba * w;
            wSum += w;
        }
    }
    float ao = clamp(aoSum / max(wSum, 1e-4), 0.22, 1.0);
    float3 godRays = max(raySum / max(wSum, 1e-4), float3(0.0));

    // Adaptive scene daylight probe keeps caves & night naturally moody.
    float3 probeA = srgbToLinear(colortex0.sample(linSamp, float2(0.5, 0.14)).rgb);
    float3 probeB = srgbToLinear(colortex0.sample(linSamp, float2(0.5, 0.26)).rgb);
    float3 sampledSky = mix(probeA, probeB, 0.5);
    float sceneLight = clamp(luma(sampledSky) * 1.45, 0.08, 1.25);

    // 1. Lush Rayleigh/Mie sky gradient & warm golden sun halo.
    float2 sunUV = float2(0.72, 0.22);
    float3 rayleighZenith = float3(0.14, 0.36, 0.82) * sceneLight;
    float3 mieHorizon = float3(0.86, 0.80, 0.72) * sceneLight;
    float horizonT = clamp(pow(max(in.uv.y * 1.65, 0.0), 1.35), 0.0, 1.0);
    float3 atmoSky = mix(rayleighZenith, mieHorizon, horizonT);
    float sunDot = exp(-pow(max(length(in.uv - sunUV) * 2.4, 0.0), 1.5));
    atmoSky += float3(1.0, 0.78, 0.45) * (sunDot * 0.42 * sceneLight);

    if (isSky) {
        // Blend MCPE clouds/sun/moon cleanly with lush Rayleigh/Mie scattering.
        float cloudKeep = smoothstep(0.65, 0.98, max(src.r, max(src.g, src.b)));
        src = mix(mix(src, atmoSky, 0.48), src * float3(1.04, 1.00, 0.95), cloudKeep * 0.72);
    } else {
        // 2. Depth-split water detection guarded by true sky threshold (nd0 < 0.999995)
        //    with smooth distance fade to eliminate jagged vertical sky/ocean strips.
        float waterDepthGap = opaqueZ - viewZ;
        bool isWater = (nd0 < kSkyDepthThreshold) &&
                       ((nw.w > 0.5) || ((nd1 - nd0) > 0.0 && waterDepthGap > 0.03));
        float waterDistFade = smoothstep(220.0, 28.0, viewZ);

        // 3. BSL/Complementary warm sunlight & cool ambient split + SSAO contact shadows.
        float3 sunDir = safeNormalize(float3(0.46, 0.68, -0.56), float3(0.0, 0.8, 0.6));
        float ndl = clamp(dot(normal, sunDir) * 0.5 + 0.5, 0.0, 1.0);
        float aoApplied = mix(1.0, ao, clamp(shadowDepth * 1.15, 0.0, 1.0));
        float3 warmSun = float3(1.10, 0.99, 0.86);
        float3 coolShade = float3(0.76, 0.84, 1.04);
        float3 splitTint = mix(coolShade, warmSun, ndl);
        float splitAmt = clamp(0.18 + shadowDepth * 0.28, 0.0, 0.52);

        if (!isWater) {
            src *= mix(float3(1.0), splitTint, splitAmt * sceneLight);
            src *= aoApplied;
        }

        // 4. Animated reflective water with dual-octave FBM waves & Beer-Lambert absorption.
        float effectiveWaterFX = waterReflect * waterDistFade;
        if (kWaterFXEnabled && isWater && effectiveWaterFX > 0.01) {
            float thickness = clamp(max(waterDepthGap, 0.0) * 0.16, 0.06, 1.0);
            float t = u.frameTimeCounter;
            float2 waveCoord = in.uv * float2(18.0, 12.0) + float2(0.0, min(viewZ, 96.0) * 0.05);
            float hC = waterHeightFBM(waveCoord, t);
            float hX = waterHeightFBM(waveCoord + float2(0.14, 0.0), t);
            float hY = waterHeightFBM(waveCoord + float2(0.0, 0.14), t);
            float2 grad = float2(hX - hC, hY - hC) * (2.2 + 1.4 * thickness) * waterDistFade;

            // Beer-Lambert depth absorption: clear turquoise shallows -> rich sapphire deep.
            float3 absorption = exp(-float3(0.72, 0.28, 0.12) * (thickness * 1.65));
            float3 shallowTint = float3(0.18, 0.58, 0.66) * sceneLight;
            float3 deepTint = float3(0.03, 0.15, 0.30) * sceneLight;
            float3 waterBody = mix(src * absorption, mix(shallowTint, deepTint, thickness), thickness * 0.32);

            // Subtle Schlick Fresnel reflection of sky/horizon + screen-space flipped scene.
            float3 waveN = safeNormalize(normal + float3(grad.x * 0.40, grad.y * 0.40, 0.0), normal);
            float3 viewDir = safeNormalize(float3(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0, 1.6), float3(0.0, 0.0, 1.0));
            float ndotv = clamp(abs(dot(waveN, viewDir)), 0.0, 1.0);
            float fresnel = 0.06 + 0.68 * pow(max(1.0 - ndotv, 0.0), 4.0);

            float2 reflUV = clamp(float2(in.uv.x, 1.0 - in.uv.y) + grad * 0.010, 0.0, 1.0);
            float3 screenRefl = srgbToLinear(colortex0.sample(linSamp, reflUV).rgb);
            float3 reflCol = mix(atmoSky, screenRefl, 0.36);
            waterBody = mix(waterBody, reflCol, clamp(fresnel * effectiveWaterFX * 0.68, 0.0, 0.62));

            // Crisp animated sun specular glints on wave crests.
            float3 halfVec = safeNormalize(sunDir - viewDir, sunDir);
            float spec = pow(max(dot(waveN, halfVec), 0.0), 64.0);
            waterBody += float3(1.0, 0.90, 0.68) * (spec * effectiveWaterFX * 0.85 * sceneLight);

            // Subtle shoreline highlight where water meets opaque blocks.
            float foam = smoothstep(0.16, 0.015, thickness) * 0.18 * waterDistFade;
            waterBody = mix(waterBody, float3(0.88, 0.95, 1.0) * sceneLight, foam);

            src = mix(src, waterBody, waterDistFade);
        }

        // 5. Distance-based atmospheric haze (exact 0.0 blend when fogDensity == 0.00).
        if (fogDensity > 0.0005) {
            float dNorm = max(viewZ - 16.0, 0.0);
            float fogAmt = 1.0 - exp(-pow(max(dNorm * 0.0052, 0.0), 1.30) * fogDensity);
            fogAmt = clamp(fogAmt, 0.0, 0.72);
            float3 horizonFog = mix(mieHorizon, u.fogColor.rgb * sceneLight, 0.35);
            src = mix(src, horizonFog, fogAmt);
        }
    }

    // 6. Volumetric golden sun shafts (focused around sun disc).
    if (kGodRayTaps > 0 && godRaysAmt > 0.001) {
        src += godRays * (godRaysAmt * 0.62 * sceneLight);
    }

    // 7. Soft half-res highlight bloom.
    if (bloomStrength > 0.001) {
        float3 bloom = max(bloomTex.sample(linSamp, in.uv).rgb, float3(0.0));
        src += bloom * (bloomStrength * 0.44);
    }

    // 8. Lifted-toe ACES filmic tonemapping + clean foliage vibrance + subtle vignette.
    float3 mapped = cinemaACES(src * exposure);
    if (vibrance > 0.001) {
        mapped = clamp(vibranceLinear(mapped, vibrance), 0.0, 1.0);
    }
    float2 centered = in.uv * 2.0 - 1.0;
    float vig = 1.0 - smoothstep(0.72, 2.25, dot(centered, centered)) * 0.08;
    mapped *= vig;

    return float4(safeRGB(linearToSrgb(mapped)), 1.0);
}
)MSL";

// ---------------------------------------------------------------------------
// Helpers (pure C / Obj-C — zero dynamic C++ global constructors)
// ---------------------------------------------------------------------------

static os_unfair_lock g_debugLogLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock g_sessionLogLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock g_fullReportLock = OS_UNFAIR_LOCK_INIT;
static uint64_t g_compiledPackSeq = 0;

static NSString *fullReportPath(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!docs.firstObject) return nil;
    NSString *dir = [docs.firstObject stringByAppendingPathComponent:@"MetalRTX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"metalrtx_full_report.txt"];
}

extern "C" void MRTXFullReportReset(NSString *banner) {
    os_unfair_lock_lock(&g_fullReportLock);
    NSString *path = fullReportPath();
    if (path) {
        NSString *payload = [NSString stringWithFormat:@"%@\n", banner ?: @"=== MetalRTX Full Report ==="];
        [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    os_unfair_lock_unlock(&g_fullReportLock);
}

extern "C" void MRTXFullReportAppend(NSString *text) {
    if (!text.length) return;
    os_unfair_lock_lock(&g_fullReportLock);
    NSString *path = fullReportPath();
    if (path) {
        NSString *line = [text hasSuffix:@"\n"] ? text : [text stringByAppendingString:@"\n"];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
        } else {
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            unsigned long long fsz = [attrs[NSFileSize] unsignedLongLongValue];
            // Cap unified report at ~2 MB so long sessions stay lightweight on device.
            if (fsz > (2ULL * 1024ULL * 1024ULL)) {
                NSData *tailNote = [@"[FULL REPORT ROTATED >2MB]\n" dataUsingEncoding:NSUTF8StringEncoding];
                NSMutableData *buf = [NSMutableData dataWithData:tailNote];
                if (data) [buf appendData:data];
                [buf writeToFile:path atomically:YES];
            } else if (data) {
                NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
                if (fh) {
                    @try {
                        [fh seekToEndOfFile];
                        [fh writeData:data];
                    } @catch (NSException *ex) {
                        // Ignore transient IO failures.
                    } @finally {
                        [fh closeFile];
                    }
                }
            }
        }
    }
    os_unfair_lock_unlock(&g_fullReportLock);
}

extern "C" void MRTXFullReportError(NSString *source, NSString *message) {
    NSString *safeSrc = source.length ? source : @"runtime";
    NSString *safeMsg = message.length ? message : @"Unknown error";
    NSString *banner = [NSString stringWithFormat:
        @"\n[ERROR] [%@] [%@]\n  %@\n",
        [NSDate date], safeSrc,
        [safeMsg stringByReplacingOccurrencesOfString:@"\n" withString:@"\n  "]];
    MRTXFullReportAppend(banner);
}

static NSString *sessionLogPath(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!docs.firstObject) return nil;
    return [docs.firstObject stringByAppendingPathComponent:@"metalrtx_session_log.txt"];
}

extern "C" void MRTXSessionLogReset(NSString *banner) {
    os_unfair_lock_lock(&g_sessionLogLock);
    NSString *path = sessionLogPath();
    if (path) {
        NSString *payload = [NSString stringWithFormat:@"%@\n", banner ?: @"=== MetalRTX v0.8.0 Session Log ==="];
        [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    os_unfair_lock_unlock(&g_sessionLogLock);
    MRTXFullReportReset(banner);
}

extern "C" void MRTXSessionLogAppend(NSString *text) {
    if (!text.length) return;
    os_unfair_lock_lock(&g_sessionLogLock);
    NSString *path = sessionLogPath();
    if (path) {
        NSString *line = [text hasSuffix:@"\n"] ? text : [text stringByAppendingString:@"\n"];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
        } else {
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            unsigned long long fsz = [attrs[NSFileSize] unsignedLongLongValue];
            // Cap session log at ~1 MB to stay lightweight on device.
            if (fsz > (1024ULL * 1024ULL)) {
                NSData *tailNote = [@"[SESSION LOG TRUNCATED >1MB]\n" dataUsingEncoding:NSUTF8StringEncoding];
                NSMutableData *buf = [NSMutableData dataWithData:tailNote];
                if (data) [buf appendData:data];
                [buf writeToFile:path atomically:YES];
            } else if (data) {
                NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
                if (fh) {
                    @try {
                        [fh seekToEndOfFile];
                        [fh writeData:data];
                    } @catch (NSException *ex) {
                        // Ignore transient IO failures.
                    } @finally {
                        [fh closeFile];
                    }
                }
            }
        }
    }
    os_unfair_lock_unlock(&g_sessionLogLock);
    MRTXFullReportAppend(text);
}

static NSString *packsRootDir(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!docs.firstObject) return nil;
    return [docs.firstObject stringByAppendingPathComponent:@"MetalRTX/packs"];
}

static NSString *errorLogPath(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!docs.firstObject) return nil;
    return [docs.firstObject stringByAppendingPathComponent:@"metalrtx_error.txt"];
}

static NSString *debugLogPath(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!docs.firstObject) return nil;
    return [docs.firstObject stringByAppendingPathComponent:@"metalrtx_debug.txt"];
}

extern "C" void MRTXPackManagerLogDebug(NSString *line) {
    if (!line.length) return;
    NSLog(@"[MetalRTX] %@", line);
    os_unfair_lock_lock(&g_debugLogLock);
    NSString *path = debugLogPath();
    if (path) {
        NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
        // Keep log bounded (~48 KB) so it never grows unbounded across long play sessions.
        if (existing.length > 49152) {
            existing = [existing substringFromIndex:(existing.length - 32768)];
        }
        NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line];
        [[existing stringByAppendingString:entry] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    os_unfair_lock_unlock(&g_debugLogLock);
    MRTXFullReportAppend([NSString stringWithFormat:@"[DEBUG] %@", line]);
}

static uint64_t fnv1aBytes(const void *data, size_t len, uint64_t seed = 14695981039346656037ULL) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = seed;
    for (size_t i = 0; i < len; ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static NSURL *packArchiveURL(uint64_t hashKey) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    if (!caches.firstObject) return nil;
    NSString *name = [NSString stringWithFormat:@"metalrtx_pack_%016llx.metallib", (unsigned long long)hashKey];
    return [NSURL fileURLWithPath:[caches.firstObject stringByAppendingPathComponent:name]];
}

static void writePackErrorLog(NSString *packId, NSString *msg) {
    NSString *safeMsg = msg ?: @"Unknown pack error";
    NSLog(@"[MetalRTXPack] ERROR (%@): %@", packId ?: @"?", safeMsg);
    NSString *path = errorLogPath();
    if (path) {
        NSString *payload = [NSString stringWithFormat:@"[%@] [%@] %@\n", [NSDate date], packId ?: @"?", safeMsg];
        [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    NSString *oneLine = [[safeMsg stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                         stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if (oneLine.length > 220) oneLine = [oneLine substringToIndex:220];
    MRTXFullReportError([NSString stringWithFormat:@"pack:%@", packId ?: @"?"], safeMsg);
    MRTXSessionLogAppend([NSString stringWithFormat:@"[PACK_ERROR %@] %@", packId ?: @"?", safeMsg]);
    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_compile_error id=%@ err=%@", packId ?: @"?", oneLine]);
}

static BOOL isVersionOlderThan(NSString *existing, NSString *target) {
    if (![existing isKindOfClass:[NSString class]] || !existing.length) return YES;
    NSArray<NSString *> *a = [existing componentsSeparatedByString:@"."];
    NSArray<NSString *> *b = [target componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < 3; ++i) {
        NSInteger av = (i < a.count) ? [a[i] integerValue] : 0;
        NSInteger bv = (i < b.count) ? [b[i] integerValue] : 0;
        if (av < bv) return YES;
        if (av > bv) return NO;
    }
    return NO;
}

static NSString *const kKeyActivePackId      = @"com.metalrtx.activePackId";
static NSString *const kKeyAutoDefaultV042   = @"com.metalrtx.packAutoDefaultV042";

static NSString *profileKeyForPack(NSString *packId) {
    return [NSString stringWithFormat:@"com.metalrtx.pack.%@.profile", packId];
}

static NSString *optionsKeyForPack(NSString *packId) {
    return [NSString stringWithFormat:@"com.metalrtx.pack.%@.options", packId];
}

static NSString *optionsVerKeyForPack(NSString *packId) {
    return [NSString stringWithFormat:@"com.metalrtx.pack.%@.version", packId];
}

static id coerceOptionValue(MRTXPackOption *opt, id raw) {
    if (!opt) return raw;
    if (!raw || raw == [NSNull null]) return opt.defaultVal;
    if ([opt.type isEqualToString:@"bool"]) {
        return @([raw boolValue]);
    } else if ([opt.type isEqualToString:@"int"]) {
        NSInteger v = [raw integerValue];
        if (opt.maxVal > opt.minVal) {
            if (v < (NSInteger)opt.minVal) v = (NSInteger)opt.minVal;
            if (v > (NSInteger)opt.maxVal) v = (NSInteger)opt.maxVal;
        }
        return @(v);
    } else if ([opt.type isEqualToString:@"enum"]) {
        NSInteger idx = [raw integerValue];
        if (opt.enumValues.count > 0) {
            if (idx < 0) idx = 0;
            if (idx >= (NSInteger)opt.enumValues.count) idx = (NSInteger)opt.enumValues.count - 1;
        }
        return @(idx);
    } else {
        double v = [raw doubleValue];
        if (opt.maxVal > opt.minVal) {
            if (v < opt.minVal) v = opt.minVal;
            if (v > opt.maxVal) v = opt.maxVal;
        }
        return @(v);
    }
}

static MTLPixelFormat parsePixelFormat(NSString *fmtStr) {
    if (![fmtStr isKindOfClass:[NSString class]] || !fmtStr.length) return MTLPixelFormatRGBA16Float;
    NSString *low = fmtStr.lowercaseString;
    if ([low isEqualToString:@"r8"] || [low isEqualToString:@"r8unorm"]) return MTLPixelFormatR8Unorm;
    if ([low isEqualToString:@"rg8"] || [low isEqualToString:@"rg8unorm"]) return MTLPixelFormatRG8Unorm;
    if ([low isEqualToString:@"rgba8"] || [low isEqualToString:@"rgba8unorm"]) return MTLPixelFormatRGBA8Unorm;
    if ([low isEqualToString:@"rgba8_snorm"] || [low isEqualToString:@"rgba8snorm"]) return MTLPixelFormatRGBA8Snorm;
    if ([low isEqualToString:@"bgra8"] || [low isEqualToString:@"bgra8unorm"]) return MTLPixelFormatBGRA8Unorm;
    if ([low isEqualToString:@"r16f"] || [low isEqualToString:@"r16float"]) return MTLPixelFormatR16Float;
    if ([low isEqualToString:@"rg16f"] || [low isEqualToString:@"rg16float"]) return MTLPixelFormatRG16Float;
    if ([low isEqualToString:@"rgba16f"] || [low isEqualToString:@"rgba16float"]) return MTLPixelFormatRGBA16Float;
    if ([low isEqualToString:@"r32f"] || [low isEqualToString:@"r32float"]) return MTLPixelFormatR32Float;
    if ([low isEqualToString:@"rg32f"] || [low isEqualToString:@"rg32float"]) return MTLPixelFormatRG32Float;
    if ([low isEqualToString:@"rgba32f"] || [low isEqualToString:@"rgba32float"]) return MTLPixelFormatRGBA32Float;
    if ([low isEqualToString:@"rgb10_a2"] || [low isEqualToString:@"rgb10a2unorm"]) return MTLPixelFormatRGB10A2Unorm;
    if ([low isEqualToString:@"r11f_g11f_b10f"] || [low isEqualToString:@"rg11b10float"]) return MTLPixelFormatRG11B10Float;
    return MTLPixelFormatRGBA16Float;
}

static NSString *pixelFormatLogName(MTLPixelFormat fmt) {
    switch (fmt) {
        case MTLPixelFormatR8Unorm:       return @"r8";
        case MTLPixelFormatRG8Unorm:      return @"rg8";
        case MTLPixelFormatRGBA8Unorm:    return @"rgba8";
        case MTLPixelFormatRGBA8Snorm:    return @"rgba8_snorm";
        case MTLPixelFormatBGRA8Unorm:    return @"bgra8";
        case MTLPixelFormatR16Float:      return @"r16f";
        case MTLPixelFormatRG16Float:     return @"rg16f";
        case MTLPixelFormatRGBA16Float:   return @"rgba16f";
        case MTLPixelFormatR32Float:      return @"r32f";
        case MTLPixelFormatRG32Float:     return @"rg32f";
        case MTLPixelFormatRGBA32Float:   return @"rgba32f";
        case MTLPixelFormatRGB10A2Unorm:  return @"rgb10_a2";
        case MTLPixelFormatRG11B10Float:  return @"r11f_g11f_b10f";
        case MTLPixelFormatInvalid:       return @"none";
        default:                          return @"unknown";
    }
}

static BOOL isFloat32PixelFormat(MTLPixelFormat fmt) {
    return (fmt == MTLPixelFormatR32Float ||
            fmt == MTLPixelFormatRG32Float ||
            fmt == MTLPixelFormatRGBA32Float);
}

static MTLBlendFactor parseBlendFactor(NSString *name, MTLBlendFactor fallback) {
    if (![name isKindOfClass:[NSString class]] || !name.length) return fallback;
    NSString *up = name.uppercaseString;
    if ([up isEqualToString:@"ZERO"]) return MTLBlendFactorZero;
    if ([up isEqualToString:@"ONE"]) return MTLBlendFactorOne;
    if ([up isEqualToString:@"SRC_COLOR"]) return MTLBlendFactorSourceColor;
    if ([up isEqualToString:@"ONE_MINUS_SRC_COLOR"]) return MTLBlendFactorOneMinusSourceColor;
    if ([up isEqualToString:@"DST_COLOR"]) return MTLBlendFactorDestinationColor;
    if ([up isEqualToString:@"ONE_MINUS_DST_COLOR"]) return MTLBlendFactorOneMinusDestinationColor;
    if ([up isEqualToString:@"SRC_ALPHA"]) return MTLBlendFactorSourceAlpha;
    if ([up isEqualToString:@"ONE_MINUS_SRC_ALPHA"]) return MTLBlendFactorOneMinusSourceAlpha;
    if ([up isEqualToString:@"DST_ALPHA"]) return MTLBlendFactorDestinationAlpha;
    if ([up isEqualToString:@"ONE_MINUS_DST_ALPHA"]) return MTLBlendFactorOneMinusDestinationAlpha;
    if ([up isEqualToString:@"SRC_ALPHA_SATURATE"]) return MTLBlendFactorSourceAlphaSaturated;
    return fallback;
}

static MTLCullMode parseCullMode(NSString *name, MTLCullMode fallback) {
    if (![name isKindOfClass:[NSString class]] || !name.length) return fallback;
    NSString *low = name.lowercaseString;
    if ([low isEqualToString:@"front"]) return MTLCullModeFront;
    if ([low isEqualToString:@"back"]) return MTLCullModeBack;
    if ([low isEqualToString:@"none"] || [low isEqualToString:@"off"] || [low isEqualToString:@"false"]) {
        return MTLCullModeNone;
    }
    return fallback;
}

static MTLVertexDescriptor *makeRenderChunkVertexDescriptor(void) {
    // Verified Standard Bedrock 26.70 RenderChunk layout (stride 20, bufferIndex 1).
    MTLVertexDescriptor *vd = [[MTLVertexDescriptor alloc] init];
    vd.attributes[0].format = MTLVertexFormatUChar4Normalized;   // a_color0
    vd.attributes[0].offset = 8;
    vd.attributes[0].bufferIndex = 1;
    vd.attributes[1].format = MTLVertexFormatHalf4;              // a_position
    vd.attributes[1].offset = 0;
    vd.attributes[1].bufferIndex = 1;
    vd.attributes[2].format = MTLVertexFormatUShort2Normalized;  // a_texcoord0
    vd.attributes[2].offset = 12;
    vd.attributes[2].bufferIndex = 1;
    vd.attributes[3].format = MTLVertexFormatUShort2Normalized;  // a_texcoord1
    vd.attributes[3].offset = 16;
    vd.attributes[3].bufferIndex = 1;
    vd.layouts[1].stride = 20;
    vd.layouts[1].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[1].stepRate = 1;
    return vd;
}

static NSString *inferPassStage(NSDictionary *pdDict, NSString *passName, BOOL isFinal) {
    if ([pdDict[@"stage"] isKindOfClass:[NSString class]] && [(NSString *)pdDict[@"stage"] length] > 0) {
        return [(NSString *)pdDict[@"stage"] lowercaseString];
    }
    if (isFinal || [[passName lowercaseString] isEqualToString:@"final"]) return @"final";
    NSString *low = passName.lowercaseString;
    if ([low hasPrefix:@"shadow"]) return @"shadow";
    if ([low hasPrefix:@"gbuffers_"]) return @"gbuffers";
    if ([low hasPrefix:@"deferred"]) return @"deferred";
    return @"composite";
}

static void parseClearColorValue(id raw, MTLClearColor *outColor) {
    if (!outColor) return;
    if ([raw isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)raw;
        double r = (arr.count > 0 && [arr[0] respondsToSelector:@selector(doubleValue)]) ? [arr[0] doubleValue] : 0.0;
        double g = (arr.count > 1 && [arr[1] respondsToSelector:@selector(doubleValue)]) ? [arr[1] doubleValue] : 0.0;
        double b = (arr.count > 2 && [arr[2] respondsToSelector:@selector(doubleValue)]) ? [arr[2] doubleValue] : 0.0;
        double a = (arr.count > 3 && [arr[3] respondsToSelector:@selector(doubleValue)]) ? [arr[3] doubleValue] : 1.0;
        *outColor = MTLClearColorMake(r, g, b, a);
    } else if ([raw isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = (NSDictionary *)raw;
        double r = [d[@"r"] respondsToSelector:@selector(doubleValue)] ? [d[@"r"] doubleValue] : 0.0;
        double g = [d[@"g"] respondsToSelector:@selector(doubleValue)] ? [d[@"g"] doubleValue] : 0.0;
        double b = [d[@"b"] respondsToSelector:@selector(doubleValue)] ? [d[@"b"] doubleValue] : 0.0;
        double a = [d[@"a"] respondsToSelector:@selector(doubleValue)] ? [d[@"a"] doubleValue] : 1.0;
        *outColor = MTLClearColorMake(r, g, b, a);
    }
}

static id<MTLTexture> makePackPrivateTexture(id<MTLDevice> device,
                                             NSUInteger w,
                                             NSUInteger h,
                                             MTLPixelFormat fmt,
                                             NSString *label,
                                             BOOL mipmapped = NO) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                  width:(w > 0 ? w : 1)
                                                                                 height:(h > 0 ? h : 1)
                                                                              mipmapped:mipmapped];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    tex.label = label;
    return tex;
}

static NSInteger parseColortexIndex(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || !name.length) return -1;
    return planb::parseSlot(name.lowercaseString.UTF8String ?: "");
}

// Explicit false needs a separate bit. An empty list of forced flips still
// means the default swap for each attachment written by a fullscreen pass.
// Studio records inputs before SPIR-V optimization. Preserve the hardware
// indices but drop unused slots, including aliases of the render target.
static NSArray<NSString *> *liveTextureInputs(NSArray<NSString *> *names, NSString *msl, NSString *entry) {
    if (!names.count || !msl.length || !entry.length) return names;
    NSRange fn = [msl rangeOfString:[entry stringByAppendingString:@"("]];
    if (fn.location == NSNotFound) return names;
    NSRange body = [msl rangeOfString:@"{" options:0 range:NSMakeRange(NSMaxRange(fn), msl.length - NSMaxRange(fn))];
    if (body.location == NSNotFound) return names;
    NSString *signature = [msl substringWithRange:NSMakeRange(fn.location, body.location - fn.location)];
    if ([signature containsString:@"[[id("] || [signature containsString:@"[[texture ("]) return names;
    NSMutableArray<NSString *> *live = [names mutableCopy];
    for (NSUInteger i = 0; i < names.count; ++i) {
        NSString *token = [NSString stringWithFormat:@"[[texture(%lu)]]", (unsigned long)i];
        NSRange slot = [signature rangeOfString:token];
        NSRange separator = [signature rangeOfString:@"," options:NSBackwardsSearch
                                               range:NSMakeRange(0, slot.location == NSNotFound ? 0 : slot.location)];
        NSUInteger start = separator.location == NSNotFound ? 0 : NSMaxRange(separator);
        if (slot.location == NSNotFound ||
            [signature rangeOfString:@"_mrtx_unused_tex_" options:0
                               range:NSMakeRange(start, slot.location - start)].location != NSNotFound)
            live[i] = @"";
    }
    return live;
}

static void readFlipOverrides(NSString *properties, NSString *program, NSDictionary *overrides,
                              uint32_t &force, uint32_t &disable) {
    NSString *prefix = [NSString stringWithFormat:@"flip.%@.", program.lowercaseString];
    auto setOverride = [&](NSString *key, BOOL enabled) {
        uint32_t bit = planb::slotBit((int)parseColortexIndex(key));
        force = enabled ? force | bit : force & ~bit;
        disable = enabled ? disable & ~bit : disable | bit;
    };
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSString *line in [properties componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *entry = [line.lowercaseString stringByTrimmingCharactersInSet:space];
        if (![entry hasPrefix:prefix]) continue;
        NSArray<NSString *> *parts = [[entry substringFromIndex:prefix.length] componentsSeparatedByString:@"="];
        if (parts.count != 2) continue;
        NSString *value = [parts[1] stringByTrimmingCharactersInSet:space];
        if ([value isEqualToString:@"false"] || [value isEqualToString:@"true"])
            setOverride([parts[0] stringByTrimmingCharactersInSet:space], value.boolValue);
    }
    for (NSString *key in overrides) {
        if ([overrides[key] respondsToSelector:@selector(boolValue)]) setOverride(key, [overrides[key] boolValue]);
    }
}

static NSArray<NSNumber *> *parseMRTColorSlotsFromSource(NSString *src,
                                                            NSString *fragName,
                                                            NSUInteger fallbackCount,
                                                            BOOL *outIsVoidFragment) {
    if (outIsVoidFragment) *outIsVoidFragment = NO;
    if (src.length && fragName.length) {
        NSString *pat = [NSString stringWithFormat:@"\\bfragment\\s+([A-Za-z_][A-Za-z0-9_]*)\\s+%@\\s*\\(",
                         [NSRegularExpression escapedPatternForString:fragName]];
        NSRegularExpression *fragRe = [NSRegularExpression regularExpressionWithPattern:pat options:0 error:nil];
        NSTextCheckingResult *fm = [fragRe firstMatchInString:src options:0 range:NSMakeRange(0, src.length)];
        if (fm && fm.numberOfRanges >= 2) {
            NSString *retType = [src substringWithRange:[fm rangeAtIndex:1]];
            if ([retType isEqualToString:@"void"]) {
                if (outIsVoidFragment) *outIsVoidFragment = YES;
                return @[];
            }
            if ([retType isEqualToString:@"float4"]) {
                return @[@0];
            }
            NSString *structMarker = [NSString stringWithFormat:@"struct %@", retType];
            NSRange structRange = [src rangeOfString:structMarker];
            if (structRange.location != NSNotFound) {
                NSRange openB = [src rangeOfString:@"{" options:0 range:NSMakeRange(structRange.location, src.length - structRange.location)];
                NSRange closeB = (openB.location != NSNotFound)
                    ? [src rangeOfString:@"}" options:0 range:NSMakeRange(openB.location, src.length - openB.location)]
                    : NSMakeRange(NSNotFound, 0);
                if (openB.location != NSNotFound && closeB.location != NSNotFound && closeB.location > openB.location) {
                    NSString *body = [src substringWithRange:NSMakeRange(openB.location + 1, closeB.location - openB.location - 1)];
                    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\[\\[color\\((\\d+)\\)\\]\\]"
                                                                                        options:0
                                                                                          error:nil];
                    NSArray<NSTextCheckingResult *> *matches = [re matchesInString:body options:0 range:NSMakeRange(0, body.length)];
                    NSMutableArray<NSNumber *> *slots = [NSMutableArray array];
                    for (NSTextCheckingResult *m in matches) {
                        if (m.numberOfRanges >= 2) {
                            NSInteger sl = [[body substringWithRange:[m rangeAtIndex:1]] integerValue];
                            if (sl >= 0 && sl < 8 && ![slots containsObject:@(sl)]) {
                                [slots addObject:@(sl)];
                            }
                        }
                    }
                    if (slots.count > 0) {
                        [slots sortUsingSelector:@selector(compare:)];
                        return slots;
                    }
                }
            }
        }
    }
    NSUInteger count = std::min<NSUInteger>(fallbackCount > 0 ? fallbackCount : 1, 8);
    NSMutableArray<NSNumber *> *slots = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; ++i) [slots addObject:@(i)];
    return slots;
}

static BOOL isSafeRelativeAssetPath(NSString *relPath) {
    if (![relPath isKindOfClass:[NSString class]] || !relPath.length) return NO;
    if ([relPath hasPrefix:@"/"] || [relPath hasPrefix:@"\\"] || [relPath containsString:@":"]) return NO;
    for (NSString *part in [relPath componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@".."]) return NO;
    }
    return YES;
}

static id<MTLTexture> makeFallback2DLUT(id<MTLDevice> device) {
    if (!device) return nil;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:1
                                                                                 height:1
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    if (!tex) return nil;
    uint8_t pixel[4] = {128, 128, 128, 255};
    [tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:pixel bytesPerRow:4];
    tex.label = @"MRTX_FallbackLUT2D";
    return tex;
}

static id<MTLTexture> makeFallback3DLUT(id<MTLDevice> device) {
    if (!device) return nil;
    MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
    td.textureType = MTLTextureType3D;
    td.pixelFormat = MTLPixelFormatRGBA8Unorm;
    td.width = 1;
    td.height = 1;
    td.depth = 1;
    td.mipmapLevelCount = 1;
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    if (!tex) return nil;
    uint8_t pixel[4] = {128, 128, 128, 255};
    [tex replaceRegion:MTLRegionMake3D(0, 0, 0, 1, 1, 1)
           mipmapLevel:0
                 slice:0
             withBytes:pixel
           bytesPerRow:4
         bytesPerImage:4];
    tex.label = @"MRTX_FallbackLUT3D";
    return tex;
}

static id<MTLTexture> loadPNGLut2D(id<MTLDevice> device, NSString *fullPath, NSString *label) {
    NSData *data = [NSData dataWithContentsOfFile:fullPath];
    if (!data.length) return nil;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (!provider) return nil;
    CGImageRef cgImg = CGImageCreateWithPNGDataProvider(provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (!cgImg) return nil;

    size_t w = CGImageGetWidth(cgImg);
    size_t h = CGImageGetHeight(cgImg);
    // Support tall sprite-sheet LUTs such as SEUS-Renewed RippleAnimation*.png (128x7680).
    if (w == 0 || h == 0 || w > 16384 || h > 16384 || ((uint64_t)w * (uint64_t)h) > (16ULL * 1024ULL * 1024ULL)) {
        CGImageRelease(cgImg);
        return nil;
    }

    std::vector<uint8_t> rgba(w * h * 4, 0);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    uint32_t bi = static_cast<uint32_t>(kCGImageAlphaPremultipliedLast) |
                  static_cast<uint32_t>(kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(rgba.data(), w, h, 8, w * 4, cs, bi);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        CGImageRelease(cgImg);
        return nil;
    }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(ctx);
    CGImageRelease(cgImg);

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:w
                                                                                 height:h
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    if (!tex) return nil;
    [tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:rgba.data() bytesPerRow:w * 4];
    tex.label = label;
    return tex;
}

static id<MTLTexture> loadRawDatLUT(id<MTLDevice> device, NSString *fullPath, MRTXLUTInfo *lut, NSString *label) {
    NSData *raw = [NSData dataWithContentsOfFile:fullPath];
    if (!raw.length || lut.width == 0 || lut.height == 0) return nil;
    BOOL is3D = ([lut.dimension isEqualToString:@"3d"] && lut.depth > 0);
    NSUInteger w = lut.width;
    NSUInteger h = lut.height;
    NSUInteger d = is3D ? lut.depth : 1;
    NSUInteger count = w * h * d;
    if (count == 0 || count > (256 * 256 * 256)) return nil;

    NSString *ifmt = (lut.internalFormat ?: @"").uppercaseString;
    MTLPixelFormat targetFmt = MTLPixelFormatRGBA8Unorm;
    NSUInteger bytesPerPixel = 4;
    std::vector<uint8_t> upload;

    if ([ifmt isEqualToString:@"R8"] && raw.length >= count) {
        targetFmt = MTLPixelFormatR8Unorm;
        bytesPerPixel = 1;
        upload.assign(static_cast<const uint8_t *>(raw.bytes), static_cast<const uint8_t *>(raw.bytes) + count);
    } else if ([ifmt isEqualToString:@"RGB16F"] && raw.length >= count * 6) {
        // Expand 3x uint16 half-float -> RGBA16Float (alpha = 0x3C00 = 1.0f).
        targetFmt = MTLPixelFormatRGBA16Float;
        bytesPerPixel = 8;
        upload.resize(count * 8);
        const uint16_t *src16 = static_cast<const uint16_t *>(raw.bytes);
        uint16_t *dst16 = reinterpret_cast<uint16_t *>(upload.data());
        for (NSUInteger i = 0; i < count; ++i) {
            dst16[i * 4 + 0] = src16[i * 3 + 0];
            dst16[i * 4 + 1] = src16[i * 3 + 1];
            dst16[i * 4 + 2] = src16[i * 3 + 2];
            dst16[i * 4 + 3] = 0x3C00;
        }
    } else if ([ifmt isEqualToString:@"RGBA16F"] && raw.length >= count * 8) {
        targetFmt = MTLPixelFormatRGBA16Float;
        bytesPerPixel = 8;
        upload.assign(static_cast<const uint8_t *>(raw.bytes), static_cast<const uint8_t *>(raw.bytes) + count * 8);
    } else if (raw.length >= count * 4) {
        targetFmt = MTLPixelFormatRGBA8Unorm;
        bytesPerPixel = 4;
        upload.assign(static_cast<const uint8_t *>(raw.bytes), static_cast<const uint8_t *>(raw.bytes) + count * 4);
    } else {
        return nil;
    }

    MTLTextureDescriptor *td = nil;
    if (is3D) {
        td = [[MTLTextureDescriptor alloc] init];
        td.textureType = MTLTextureType3D;
        td.pixelFormat = targetFmt;
        td.width = w;
        td.height = h;
        td.depth = d;
        td.mipmapLevelCount = 1;
    } else {
        td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:targetFmt width:w height:h mipmapped:NO];
    }
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    if (!tex) return nil;

    NSUInteger bpr = w * bytesPerPixel;
    NSUInteger bpi = bpr * h;
    if (is3D) {
        [tex replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, d)
               mipmapLevel:0
                     slice:0
                 withBytes:upload.data()
               bytesPerRow:bpr
             bytesPerImage:bpi];
    } else {
        [tex replaceRegion:MTLRegionMake2D(0, 0, w, h)
               mipmapLevel:0
                 withBytes:upload.data()
               bytesPerRow:bpr];
    }
    tex.label = label;
    return tex;
}

static NSString *formatTelemetryStatus(MRTXCompiledPack *pack, NSString *profLabel) {
    NSString *base = profLabel.length ? [NSString stringWithFormat:@"Active · %@", profLabel] : @"Active";
    if (!pack) return base;
    NSMutableString *s = nil;
    if (pack.geometryPasses.count > 0) {
        s = [NSMutableString stringWithFormat:@"%@ · %lu+%luG passes · %lu MRT · %lu LUTs",
             base,
             (unsigned long)pack.passes.count,
             (unsigned long)pack.geometryPasses.count,
             (unsigned long)pack.mrtPassCount,
             (unsigned long)pack.lutCount];
    } else {
        s = [NSMutableString stringWithFormat:@"%@ · %lu passes · %lu MRT · %lu LUTs",
             base,
             (unsigned long)pack.passes.count,
             (unsigned long)pack.mrtPassCount,
             (unsigned long)pack.lutCount];
    }
    if (pack.skippedPassCount > 0) {
        [s appendFormat:@" (%lu skipped)", (unsigned long)pack.skippedPassCount];
    }
    return s;
}

// ---------------------------------------------------------------------------
// MRTXPackManager Implementation
// ---------------------------------------------------------------------------

@interface MRTXPackManager () {
    os_unfair_lock _lock;
    dispatch_queue_t _compileQueue;
    uint64_t _compileGen;
    float _uniformParams[32];
}
@property (nonatomic, strong) id<MTLDevice> cachedDevice;
@property (nonatomic, strong) NSArray<MRTXPackInfo *> *packList;
@property (nonatomic, strong) NSString *selectedPackId;
@property (nonatomic, strong) NSString *selectedProfile;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *optionValues;
@property (nonatomic, strong) MRTXCompiledPack *compiledPack;
@property (nonatomic, strong) NSString *currentStatus;
@property (nonatomic, assign) BOOL compilingFlag;
@property (nonatomic, assign) BOOL errorFlag;
@property (nonatomic, strong) MRTXPackStatusBlock statusBlock;
@end

@implementation MRTXPackManager

+ (instancetype)shared {
    static MRTXPackManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[MRTXPackManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _compileQueue = dispatch_queue_create("com.metalrtx.pack.compiler", DISPATCH_QUEUE_SERIAL);
        _compileGen = 0;
        memset(_uniformParams, 0, sizeof(_uniformParams));
        _packList = @[];
        _selectedPackId = @"";
        _optionValues = [NSMutableDictionary dictionary];
        _currentStatus = @"";
    }
    return self;
}

- (void)installReferencePackIfNeeded {
    NSString *root = packsRootDir();
    if (!root) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *packDir = [root stringByAppendingPathComponent:kRefPackFolderName];
    NSString *manifestPath = [packDir stringByAppendingPathComponent:@"manifest.json"];
    NSString *shaderPath = [packDir stringByAppendingPathComponent:@"shaders.metal"];

    BOOL shouldWrite = ![fm fileExistsAtPath:manifestPath] || ![fm fileExistsAtPath:shaderPath];
    if (!shouldWrite) {
        NSData *existing = [NSData dataWithContentsOfFile:manifestPath];
        if (existing) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:existing options:0 error:nil];
            NSString *ver = [json isKindOfClass:[NSDictionary class]] ? json[@"version"] : nil;
            if (isVersionOlderThan(ver, kRefPackVersion)) {
                shouldWrite = YES;
            }
        } else {
            shouldWrite = YES;
        }
    }

    if (shouldWrite) {
        [fm createDirectoryAtPath:packDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *manifestStr = [NSString stringWithUTF8String:kRefCinemaManifestJSON];
        NSString *shaderStr = [NSString stringWithUTF8String:kRefCinemaShadersMSL];
        [manifestStr writeToFile:manifestPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [shaderStr writeToFile:shaderPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_installed id=%@ version=%@", kRefPackId, kRefPackVersion]);
    }
}

- (MRTXPackInfo *)parseManifestAtPackDir:(NSString *)packDir {
    NSString *manifestPath = [packDir stringByAppendingPathComponent:@"manifest.json"];
    NSData *data = [NSData dataWithContentsOfFile:manifestPath];
    if (!data) return nil;

    NSError *err = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (![parsed isKindOfClass:[NSDictionary class]] || err) {
        NSLog(@"[MetalRTXPack] Invalid manifest at %@: %@", manifestPath, err);
        return nil;
    }

    NSDictionary *dict = (NSDictionary *)parsed;
    MRTXPackInfo *info = [[MRTXPackInfo alloc] init];
    NSString *folder = packDir.lastPathComponent;
    info.packId = folder.stringByDeletingPathExtension ?: folder;
    info.dirPath = packDir;
    info.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : info.packId;
    info.author = [dict[@"author"] isKindOfClass:[NSString class]] ? dict[@"author"] : @"Unknown";
    info.version = [dict[@"version"] isKindOfClass:[NSString class]] ? dict[@"version"] : @"1.0.0";
    info.formatVersion = [dict[@"format_version"] respondsToSelector:@selector(integerValue)]
        ? [dict[@"format_version"] integerValue] : 1;
    info.packType = [dict[@"type"] isKindOfClass:[NSString class]] ? dict[@"type"] : @"native_metal";
    info.runtimeTarget = [dict[@"runtime_target"] isKindOfClass:[NSString class]] ? dict[@"runtime_target"] : @"v0.4";

    NSDictionary *dt = [dict[@"device_target"] isKindOfClass:[NSDictionary class]] ? dict[@"device_target"] : nil;
    if (dt) {
        info.deviceTargetId = [dt[@"id"] isKindOfClass:[NSString class]] ? dt[@"id"] : @"ipad_a16";
        info.deviceMaxActivePasses = [dt[@"max_active_passes"] respondsToSelector:@selector(integerValue)]
            ? [dt[@"max_active_passes"] integerValue] : 24;
        info.deviceBufferScale = [dt[@"buffer_scale"] respondsToSelector:@selector(floatValue)]
            ? [dt[@"buffer_scale"] floatValue] : 1.0f;
    } else {
        info.deviceTargetId = @"ipad_a16";
        info.deviceMaxActivePasses = 24;
        info.deviceBufferScale = 1.0f;
    }

    // Parse gbufferContract emitted by Studio v0.5.0 (with smart fallback defaults for v0.5 packs).
    MRTXGBufferContract *gc = [[MRTXGBufferContract alloc] init];
    gc.sceneColorSlot = 0;
    gc.normalSlot = 2;
    gc.normalEncoding = @"view_01";
    gc.lightmapSlot = 1;
    gc.lightmapChannels = @"rg";
    gc.materialSlot = -1;
    gc.recommendedExposure = 1.0f;
    gc.preferSoftTonemap = YES;
    NSDictionary *gcDict = [dict[@"gbufferContract"] isKindOfClass:[NSDictionary class]] ? dict[@"gbufferContract"] : nil;
    if (gcDict) {
        if ([gcDict[@"sceneColorSlot"] respondsToSelector:@selector(integerValue)]) {
            NSInteger s = [gcDict[@"sceneColorSlot"] integerValue];
            if (s >= 0 && s < 16) gc.sceneColorSlot = s;
        }
        if ([gcDict[@"normalSlot"] respondsToSelector:@selector(integerValue)]) {
            NSInteger s = [gcDict[@"normalSlot"] integerValue];
            if (s >= 0 && s < 16) gc.normalSlot = s;
        }
        if ([gcDict[@"normalEncoding"] isKindOfClass:[NSString class]]) {
            gc.normalEncoding = [gcDict[@"normalEncoding"] lowercaseString];
        }
        if ([gcDict[@"lightmapSlot"] respondsToSelector:@selector(integerValue)]) {
            NSInteger s = [gcDict[@"lightmapSlot"] integerValue];
            if (s >= 0 && s < 16) gc.lightmapSlot = s;
        }
        if ([gcDict[@"lightmapChannels"] isKindOfClass:[NSString class]]) {
            gc.lightmapChannels = [gcDict[@"lightmapChannels"] lowercaseString];
        }
        if ([gcDict[@"materialSlot"] respondsToSelector:@selector(integerValue)]) {
            NSInteger s = [gcDict[@"materialSlot"] integerValue];
            if (s >= -1 && s < 16) gc.materialSlot = s;
        }
        if ([gcDict[@"recommendedExposure"] respondsToSelector:@selector(floatValue)]) {
            float e = [gcDict[@"recommendedExposure"] floatValue];
            if (e >= 0.01f && e <= 2.50f) gc.recommendedExposure = e;
        }
        if ([gcDict[@"preferSoftTonemap"] respondsToSelector:@selector(boolValue)]) {
            gc.preferSoftTonemap = [gcDict[@"preferSoftTonemap"] boolValue];
        }
    }
    info.gbufferContract = gc;

    // Parse luts from manifest.json (supports both legacy string paths and v0.4.0 structured objects).
    NSMutableArray<MRTXLUTInfo *> *lutList = [NSMutableArray array];
    NSArray *rawLuts = [dict[@"luts"] isKindOfClass:[NSArray class]] ? dict[@"luts"] : @[];
    for (id item in rawLuts) {
        MRTXLUTInfo *lut = [[MRTXLUTInfo alloc] init];
        if ([item isKindOfClass:[NSString class]]) {
            NSString *p = (NSString *)item;
            lut.path = p;
            lut.samplerName = [[p lastPathComponent] stringByDeletingPathExtension] ?: p;
            lut.stage = @"global";
            lut.dimension = @"2d";
            lut.internalFormat = @"RGBA8";
            [lutList addObject:lut];
        } else if ([item isKindOfClass:[NSDictionary class]]) {
            NSDictionary *ld = (NSDictionary *)item;
            NSString *p = [ld[@"path"] isKindOfClass:[NSString class]] ? ld[@"path"] : nil;
            if (!p.length) continue;
            NSString *sname = [ld[@"sampler"] isKindOfClass:[NSString class]] ? ld[@"sampler"]
                            : [ld[@"name"] isKindOfClass:[NSString class]] ? ld[@"name"]
                            : [[p lastPathComponent] stringByDeletingPathExtension];
            NSString *dimStr = [ld[@"dimension"] isKindOfClass:[NSString class]] ? [ld[@"dimension"] lowercaseString]
                             : [ld[@"type"] isKindOfClass:[NSString class]] ? [ld[@"type"] lowercaseString]
                             : @"2d";
            lut.samplerName = sname ?: p;
            lut.stage = [ld[@"stage"] isKindOfClass:[NSString class]] ? ld[@"stage"] : @"global";
            lut.path = p;
            lut.dimension = [dimStr containsString:@"3d"] ? @"3d" : @"2d";
            lut.internalFormat = [ld[@"internal_format"] isKindOfClass:[NSString class]] ? ld[@"internal_format"] : @"RGBA8";
            lut.width = [ld[@"width"] respondsToSelector:@selector(unsignedIntegerValue)] ? [ld[@"width"] unsignedIntegerValue] : 0;
            lut.height = [ld[@"height"] respondsToSelector:@selector(unsignedIntegerValue)] ? [ld[@"height"] unsignedIntegerValue] : 0;
            lut.depth = [ld[@"depth"] respondsToSelector:@selector(unsignedIntegerValue)] ? [ld[@"depth"] unsignedIntegerValue] : 0;
            lut.pixelFormat = [ld[@"pixel_format"] isKindOfClass:[NSString class]] ? ld[@"pixel_format"] : @"";
            lut.dataType = [ld[@"data_type"] isKindOfClass:[NSString class]] ? ld[@"data_type"] : @"";
            [lutList addObject:lut];
        }
    }
    info.luts = lutList;

    NSDictionary *rawProfiles = [dict[@"profiles"] isKindOfClass:[NSDictionary class]] ? dict[@"profiles"] : @{};
    info.profiles = rawProfiles;
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    for (NSString *preferred in @[@"Low", @"Medium", @"High", @"Ultra"]) {
        if (rawProfiles[preferred]) [order addObject:preferred];
    }
    for (NSString *k in [rawProfiles.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (![order containsObject:k]) [order addObject:k];
    }
    info.profileOrder = order;

    NSMutableArray<MRTXPackOption *> *opts = [NSMutableArray array];
    NSArray *rawOpts = [dict[@"options"] isKindOfClass:[NSArray class]] ? dict[@"options"] : @[];
    for (id item in rawOpts) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *o = (NSDictionary *)item;
        NSString *oid = [o[@"id"] isKindOfClass:[NSString class]] ? o[@"id"] : nil;
        if (!oid.length) continue;
        MRTXPackOption *opt = [[MRTXPackOption alloc] init];
        opt.optionId = oid;
        opt.label = [o[@"label"] isKindOfClass:[NSString class]] ? o[@"label"] : oid;
        opt.category = [o[@"category"] isKindOfClass:[NSString class]] ? o[@"category"] : @"General";
        opt.type = [o[@"type"] isKindOfClass:[NSString class]] ? [o[@"type"] lowercaseString] : @"float";
        opt.binding = [o[@"binding"] isKindOfClass:[NSString class]] ? [o[@"binding"] lowercaseString] : @"uniform";
        opt.slot = [o[@"slot"] respondsToSelector:@selector(integerValue)] ? [o[@"slot"] integerValue] : -1;
        opt.hidden = [o[@"hidden"] boolValue];
        opt.minVal = [o[@"min"] respondsToSelector:@selector(doubleValue)] ? [o[@"min"] doubleValue] : 0.0;
        opt.maxVal = [o[@"max"] respondsToSelector:@selector(doubleValue)] ? [o[@"max"] doubleValue] : 1.0;
        opt.stepVal = [o[@"step"] respondsToSelector:@selector(doubleValue)] ? [o[@"step"] doubleValue] : 0.01;
        opt.enumValues = [o[@"values"] isKindOfClass:[NSArray class]] ? o[@"values"] : @[];
        opt.defaultVal = coerceOptionValue(opt, o[@"default"] ?: @0);
        [opts addObject:opt];
    }
    info.options = opts;
    return info;
}

- (void)rescanPacks {
    NSString *root = packsRootDir();
    if (!root) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];

    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    NSMutableArray<MRTXPackInfo *> *found = [NSMutableArray array];
    for (NSString *entry in [entries sortedArrayUsingSelector:@selector(compare:)]) {
        if (![entry.pathExtension.lowercaseString isEqualToString:@"mclpack"]) continue;
        NSString *full = [root stringByAppendingPathComponent:entry];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&isDir] || !isDir) continue;
        MRTXPackInfo *info = [self parseManifestAtPackDir:full];
        if (info) [found addObject:info];
    }

    os_unfair_lock_lock(&_lock);
    self.packList = found;
    os_unfair_lock_unlock(&_lock);

    NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:found.count];
    for (MRTXPackInfo *p in found) {
        if (p.packId.length) [ids addObject:p.packId];
    }
    NSString *idSummary = ids.count ? [ids componentsJoinedByString:@", "] : @"(none)";
    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_scan count=%lu packs=[%@]",
                             (unsigned long)found.count, idSummary]);
}

- (MRTXPackInfo *)findPackInfoLocked:(NSString *)packId {
    if (!packId.length) return nil;
    for (MRTXPackInfo *p in self.packList) {
        if ([p.packId isEqualToString:packId]) return p;
    }
    return nil;
}

- (void)rebuildUniformArrayLocked:(MRTXPackInfo *)info {
    memset(_uniformParams, 0, sizeof(_uniformParams));
    if (!info) return;
    for (MRTXPackOption *opt in info.options) {
        if (![opt.binding isEqualToString:@"uniform"]) continue;
        if (opt.slot < 0 || opt.slot >= 32) continue;
        id val = self.optionValues[opt.optionId] ?: opt.defaultVal;
        _uniformParams[opt.slot] = [val respondsToSelector:@selector(floatValue)] ? [val floatValue] : 0.0f;
        if (info.formatVersion == 2 && [opt.optionId isEqualToString:@"shadowmapresolution"])
            _uniformParams[opt.slot] = std::clamp(_uniformParams[opt.slot], 1.f, 2048.f);
    }
}

- (void)loadPersistedStateForPackLocked:(MRTXPackInfo *)info {
    [self.optionValues removeAllObjects];
    self.selectedProfile = nil;
    if (!info) {
        memset(_uniformParams, 0, sizeof(_uniformParams));
        return;
    }

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    // Reset stale persisted option overrides if the pack version upgraded (e.g. Cinema 1.0 -> 2.0).
    NSString *savedVer = [ud stringForKey:optionsVerKeyForPack(info.packId)];
    BOOL versionChanged = ![savedVer isEqualToString:info.version];
    if (versionChanged) {
        [ud removeObjectForKey:optionsKeyForPack(info.packId)];
        [ud removeObjectForKey:profileKeyForPack(info.packId)];
        [ud setObject:info.version forKey:optionsVerKeyForPack(info.packId)];
    }

    NSString *savedProf = [ud stringForKey:profileKeyForPack(info.packId)];
    if (savedProf && info.profiles[savedProf]) {
        self.selectedProfile = savedProf;
    } else if (info.profiles[@"High"]) {
        self.selectedProfile = @"High";
    } else {
        self.selectedProfile = info.profileOrder.firstObject;
    }

    NSDictionary *profVals = self.selectedProfile ? info.profiles[self.selectedProfile] : nil;
    NSDictionary *savedOpts = [ud dictionaryForKey:optionsKeyForPack(info.packId)];

    for (MRTXPackOption *opt in info.options) {
        id v = opt.defaultVal;
        if (profVals && profVals[opt.optionId] != nil) v = profVals[opt.optionId];
        if (savedOpts && savedOpts[opt.optionId] != nil) v = savedOpts[opt.optionId];
        self.optionValues[opt.optionId] = coerceOptionValue(opt, v);
    }
    [self rebuildUniformArrayLocked:info];
}

- (void)emitStatus:(NSString *)status compiling:(BOOL)compiling hasError:(BOOL)hasErr {
    os_unfair_lock_lock(&_lock);
    self.currentStatus = status ?: @"";
    self.compilingFlag = compiling;
    self.errorFlag = hasErr;
    MRTXPackStatusBlock blk = self.statusBlock;
    os_unfair_lock_unlock(&_lock);

    if (blk) {
        NSString *s = status ?: @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            blk(s, compiling, hasErr);
        });
    }
}

- (void)bootstrapAndScan {
    [self installReferencePackIfNeeded];
    [self rescanPacks];

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    id existingChoice = [ud objectForKey:kKeyActivePackId];
    BOOL didMigrateV042 = [ud boolForKey:kKeyAutoDefaultV042];
    NSString *targetPackId = @"";

    if (existingChoice == nil || !didMigrateV042) {
        // First launch on v0.4.2: auto-enable MetalRTX_Cinema so users immediately see native Metal shaders.
        targetPackId = kRefPackId;
        [ud setBool:YES forKey:kKeyAutoDefaultV042];
        [ud setObject:targetPackId forKey:kKeyActivePackId];
    } else if ([existingChoice isKindOfClass:[NSString class]]) {
        targetPackId = (NSString *)existingChoice;
    }

    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    id<MTLDevice> dev = nil;
    os_unfair_lock_lock(&_lock);
    info = [self findPackInfoLocked:targetPackId];
    if (info) {
        self.selectedPackId = info.packId;
        [self loadPersistedStateForPackLocked:info];
        vals = [self.optionValues copy];
        dev = self.cachedDevice;
    } else {
        self.selectedPackId = @"";
        [self loadPersistedStateForPackLocked:nil];
    }
    os_unfair_lock_unlock(&_lock);

    if (info && dev) {
        [self compilePackAsync:info optionValues:vals profileName:[self activeProfileName] device:dev];
    } else if (!info) {
        [self emitStatus:@"Built-in Post-Process" compiling:NO hasError:NO];
    }
}

- (NSArray<MRTXPackInfo *> *)availablePacks {
    os_unfair_lock_lock(&_lock);
    NSArray<MRTXPackInfo *> *list = [self.packList copy];
    os_unfair_lock_unlock(&_lock);
    return list;
}

- (NSString *)activePackId {
    os_unfair_lock_lock(&_lock);
    NSString *pid = [self.selectedPackId copy] ?: @"";
    os_unfair_lock_unlock(&_lock);
    return pid;
}

- (MRTXPackInfo *)activePackInfo {
    os_unfair_lock_lock(&_lock);
    MRTXPackInfo *info = [self findPackInfoLocked:self.selectedPackId];
    os_unfair_lock_unlock(&_lock);
    return info;
}

- (NSString *)activeProfileName {
    os_unfair_lock_lock(&_lock);
    NSString *prof = [self.selectedProfile copy];
    os_unfair_lock_unlock(&_lock);
    return prof;
}

- (NSDictionary<NSString *, id> *)activeOptionValues {
    os_unfair_lock_lock(&_lock);
    NSDictionary<NSString *, id> *dict = [self.optionValues copy] ?: @{};
    os_unfair_lock_unlock(&_lock);
    return dict;
}

- (NSString *)statusText {
    os_unfair_lock_lock(&_lock);
    NSString *s = [self.currentStatus copy] ?: @"";
    os_unfair_lock_unlock(&_lock);
    return s;
}

- (BOOL)isCompiling {
    os_unfair_lock_lock(&_lock);
    BOOL c = self.compilingFlag;
    os_unfair_lock_unlock(&_lock);
    return c;
}

- (BOOL)hasError {
    os_unfair_lock_lock(&_lock);
    BOOL e = self.errorFlag;
    os_unfair_lock_unlock(&_lock);
    return e;
}

- (void)setStatusHandler:(MRTXPackStatusBlock)handler {
    os_unfair_lock_lock(&_lock);
    self.statusBlock = handler;
    os_unfair_lock_unlock(&_lock);
}

- (MRTXCompiledPack *)currentCompiledPack {
    os_unfair_lock_lock(&_lock);
    MRTXCompiledPack *p = self.compiledPack;
    os_unfair_lock_unlock(&_lock);
    return p;
}

- (void)fillCustomUniformParams:(float *)outParams32 {
    if (!outParams32) return;
    os_unfair_lock_lock(&_lock);
    memcpy(outParams32, _uniformParams, sizeof(_uniformParams));
    os_unfair_lock_unlock(&_lock);
}

- (void)ensureDeviceInitialized:(id<MTLDevice>)device {
    if (!device) return;
    BOOL shouldKickCompile = NO;
    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    NSString *prof = nil;
    os_unfair_lock_lock(&_lock);
    if (!self.cachedDevice) {
        self.cachedDevice = device;
        if (self.selectedPackId.length > 0 && !self.compiledPack) {
            info = [self findPackInfoLocked:self.selectedPackId];
            vals = [self.optionValues copy];
            prof = [self.selectedProfile copy];
            shouldKickCompile = (info != nil);
        }
    }
    os_unfair_lock_unlock(&_lock);
    if (shouldKickCompile && info) {
        [self compilePackAsync:info optionValues:vals profileName:prof device:device];
    }
}

- (void)selectPackWithId:(NSString *)packId device:(id<MTLDevice>)device {
    NSString *target = packId ?: @"";
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:YES forKey:kKeyAutoDefaultV042];
    [ud setObject:target forKey:kKeyActivePackId];

    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    NSString *prof = nil;
    id<MTLDevice> dev = device;
    os_unfair_lock_lock(&_lock);
    if (!dev) dev = self.cachedDevice;
    else self.cachedDevice = dev;

    if (!target.length) {
        _compileGen++;
        MRTXCompiledPack *prev = self.compiledPack;
        self.selectedPackId = @"";
        [self loadPersistedStateForPackLocked:nil];
        self.compiledPack = nil;
        os_unfair_lock_unlock(&_lock);
        if (prev) {
            prev.colortexPingA = nil;
            prev.colortexPingB = nil;
            prev.lutTextures = nil;
            prev.passes = nil;
            prev.geometryPasses = nil;
            prev.gbuffersTerrainPass = nil;
            prev.gbuffersTerrainCutoutPass = nil;
            prev.gbuffersWaterPass = nil;
            prev.gbuffersEntitiesPass = nil;
            prev.gbuffersSkyBasicPass = nil;
            prev.shadowPass = nil;
        }
        [self emitStatus:@"Built-in Post-Process" compiling:NO hasError:NO];
        return;
    }

    info = [self findPackInfoLocked:target];
    if (!info) {
        self.selectedPackId = @"";
        [self loadPersistedStateForPackLocked:nil];
        self.compiledPack = nil;
        os_unfair_lock_unlock(&_lock);
        [self emitStatus:@"Error: pack missing" compiling:NO hasError:YES];
        return;
    }

    self.selectedPackId = info.packId;
    [self loadPersistedStateForPackLocked:info];
    vals = [self.optionValues copy];
    prof = [self.selectedProfile copy];
    os_unfair_lock_unlock(&_lock);

    if (dev) {
        [self compilePackAsync:info optionValues:vals profileName:prof device:dev];
    } else {
        [self emitStatus:[NSString stringWithFormat:@"Compiling %@…", info.name] compiling:YES hasError:NO];
    }
}

- (void)selectProfileNamed:(NSString *)profileName device:(id<MTLDevice>)device {
    if (!profileName.length) return;
    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    BOOL constantsChanged = NO;
    id<MTLDevice> dev = device;

    os_unfair_lock_lock(&_lock);
    if (!dev) dev = self.cachedDevice;
    else self.cachedDevice = dev;

    info = [self findPackInfoLocked:self.selectedPackId];
    NSDictionary *preset = (info && info.profiles[profileName]) ? info.profiles[profileName] : nil;
    if (!info || !preset) {
        os_unfair_lock_unlock(&_lock);
        return;
    }

    NSDictionary *oldVals = [self.optionValues copy];
    self.selectedProfile = profileName;
    for (MRTXPackOption *opt in info.options) {
        if (preset[opt.optionId] == nil) continue;
        id coerced = coerceOptionValue(opt, preset[opt.optionId]);
        id prev = oldVals[opt.optionId];
        if ([opt.binding isEqualToString:@"constant"] && (!prev || ![prev isEqual:coerced])) {
            constantsChanged = YES;
        }
        self.optionValues[opt.optionId] = coerced;
    }
    [self rebuildUniformArrayLocked:info];
    vals = [self.optionValues copy];
    NSString *packId = [info.packId copy];
    os_unfair_lock_unlock(&_lock);

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:profileName forKey:profileKeyForPack(packId)];
    [ud setObject:vals forKey:optionsKeyForPack(packId)];

    if ((constantsChanged || info.formatVersion == 2) && dev) {
        [self compilePackAsync:info optionValues:vals profileName:profileName device:dev];
    } else {
        os_unfair_lock_lock(&_lock);
        MRTXCompiledPack *cur = self.compiledPack;
        os_unfair_lock_unlock(&_lock);
        [self emitStatus:formatTelemetryStatus(cur, profileName) compiling:NO hasError:NO];
    }
}

- (void)resetActivePackDefaultsWithDevice:(id<MTLDevice>)device {
    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    NSString *prof = nil;
    id<MTLDevice> dev = device;
    os_unfair_lock_lock(&_lock);
    if (!dev) dev = self.cachedDevice;
    else self.cachedDevice = dev;
    info = [self findPackInfoLocked:self.selectedPackId];
    if (!info) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:profileKeyForPack(info.packId)];
    [ud removeObjectForKey:optionsKeyForPack(info.packId)];
    [self loadPersistedStateForPackLocked:info];
    vals = [self.optionValues copy];
    prof = [self.selectedProfile copy];
    os_unfair_lock_unlock(&_lock);

    if (dev) {
        [self compilePackAsync:info optionValues:vals profileName:prof device:dev];
    }
}

- (void)setOptionId:(NSString *)optionId value:(id)value device:(id<MTLDevice>)device {
    if (!optionId.length) return;
    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    NSString *prof = nil;
    BOOL isConstant = NO;
    id<MTLDevice> dev = device;

    os_unfair_lock_lock(&_lock);
    if (!dev) dev = self.cachedDevice;
    else self.cachedDevice = dev;

    info = [self findPackInfoLocked:self.selectedPackId];
    if (!info) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    MRTXPackOption *targetOpt = nil;
    for (MRTXPackOption *o in info.options) {
        if ([o.optionId isEqualToString:optionId]) { targetOpt = o; break; }
    }
    if (!targetOpt) {
        os_unfair_lock_unlock(&_lock);
        return;
    }

    id coerced = coerceOptionValue(targetOpt, value);
    self.optionValues[optionId] = coerced;
    isConstant = [targetOpt.binding isEqualToString:@"constant"];
    if (!isConstant) {
        [self rebuildUniformArrayLocked:info];
    }
    if (info.formatVersion == 2) {
        // The CPU builds the light basis and projection from these same values.
        if ([optionId isEqualToString:@"shadowmapresolution"]) isConstant = YES;
        MRTXCompiledPack *active = self.compiledPack;
        if ([active.info.packId isEqualToString:info.packId]) {
            if ([optionId isEqualToString:@"sunpathrotation"]) active.sunPathRotation = [coerced floatValue];
            if ([optionId isEqualToString:@"shadowdistance"]) active.shadowDistance = [coerced floatValue];
        }
    }
    vals = [self.optionValues copy];
    prof = [self.selectedProfile copy];
    NSString *packId = [info.packId copy];
    os_unfair_lock_unlock(&_lock);

    [[NSUserDefaults standardUserDefaults] setObject:vals forKey:optionsKeyForPack(packId)];

    if (isConstant && dev) {
        [self compilePackAsync:info optionValues:vals profileName:prof device:dev];
    }
}

- (void)compilePackAsync:(MRTXPackInfo *)info
            optionValues:(NSDictionary<NSString *, id> *)optionValues
             profileName:(NSString *)profileName
                  device:(id<MTLDevice>)device {
    if (!info || !device) return;

    uint64_t myGen = 0;
    os_unfair_lock_lock(&_lock);
    myGen = ++_compileGen;
    os_unfair_lock_unlock(&_lock);

    [self emitStatus:[NSString stringWithFormat:@"Compiling %@…", info.name] compiling:YES hasError:NO];

    NSString *packDir = info.dirPath;
    NSString *manifestPath = [packDir stringByAppendingPathComponent:@"manifest.json"];
    NSString *profLabel = profileName.length ? profileName : @"Default";

    dispatch_async(_compileQueue, ^{
        @autoreleasepool {
            double t0 = CACurrentMediaTime();
            @try {
                NSData *manifestData = [NSData dataWithContentsOfFile:manifestPath];
                NSDictionary *manifest = manifestData
                    ? [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil]
                    : nil;
                NSArray *rawPasses = [manifest isKindOfClass:[NSDictionary class]] && [manifest[@"passes"] isKindOfClass:[NSArray class]]
                    ? manifest[@"passes"] : nil;
                NSDictionary *variants = rawPasses && [manifest[@"profile_variants"] isKindOfClass:NSDictionary.class]
                    ? manifest[@"profile_variants"] : nil;
                if (variants.count) {
                    NSString *key = profLabel;
                    NSNumber *preset = info.profiles[key][@"taa"];
                    NSNumber *taa = optionValues[@"taa"];
                    if (taa && preset && taa.boolValue != preset.boolValue)
                        key = [key stringByAppendingFormat:@"/taa=%d", (int)taa.boolValue];
                    NSDictionary *variant = variants[key];
                    if ([variant isKindOfClass:NSDictionary.class] && [variant[@"passes"] isKindOfClass:NSArray.class])
                        rawPasses = variant[@"passes"];
                    else if (![key isEqual:manifest[@"compiled_profile"]])
                        rawPasses = nil;
                }
                if (!rawPasses.count) {
                    writePackErrorLog(info.packId, @"manifest.json has no passes");
                    [self emitStatus:@"Error: no passes in manifest" compiling:NO hasError:YES];
                    return;
                }

                MTLFunctionConstantValues *fcv = [[MTLFunctionConstantValues alloc] init];
                uint64_t usedConstMask = 0;
                uint64_t hashKey = fnv1aBytes(info.packId.UTF8String, info.packId.length);
                for (MRTXPackOption *opt in info.options) {
                    if (![opt.binding isEqualToString:@"constant"] || opt.slot < 0) continue;
                    id val = optionValues[opt.optionId] ?: opt.defaultVal;
                    NSUInteger idx = (NSUInteger)opt.slot;
                    if (idx < 64) usedConstMask |= (1ULL << idx);
                    if ([opt.type isEqualToString:@"bool"]) {
                        bool b = [val boolValue];
                        [fcv setConstantValue:&b type:MTLDataTypeBool atIndex:idx];
                        hashKey = fnv1aBytes(&b, sizeof(b), hashKey);
                    } else if ([opt.type isEqualToString:@"int"] || [opt.type isEqualToString:@"enum"]) {
                        int32_t iv = [val intValue];
                        [fcv setConstantValue:&iv type:MTLDataTypeInt atIndex:idx];
                        hashKey = fnv1aBytes(&iv, sizeof(iv), hashKey);
                    } else {
                        float fv = [val floatValue];
                        [fcv setConstantValue:&fv type:MTLDataTypeFloat atIndex:idx];
                        hashKey = fnv1aBytes(&fv, sizeof(fv), hashKey);
                    }
                }
                const BOOL isUniversalPack = info.formatVersion >= 2 || [info.runtimeTarget.lowercaseString isEqualToString:@"universal"];
                const BOOL hasCutoutConstSlot = isUniversalPack && ((usedConstMask & (1ULL << 63)) == 0);
                NSUInteger materialSites = 0;
                if (hasCutoutConstSlot) {
                    bool cutoutOff = false;
                    [fcv setConstantValue:&cutoutOff type:MTLDataTypeBool atIndex:63];
                }

                NSMutableDictionary<NSString *, id<MTLLibrary>> *libraries = [NSMutableDictionary dictionary];
                NSMutableDictionary<NSString *, NSString *> *shaderSources = [NSMutableDictionary dictionary];
                NSMutableSet<NSString *> *failedShaderFiles = [NSMutableSet set];
                MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
                // Restore fastMathEnabled = YES for all packs (v0.6.0 proved fastMath=NO cut A16 FPS 4-5x).
                // Studio v0.5.1 uses IEEE-754 integer bitmask NaN/Inf/FP16 sanitization in _mrtx_finite4(),
                // which Metal's fast-math optimizer cannot eliminate.
                const BOOL useFastMath = YES;
                opts.fastMathEnabled = useFastMath;
                hashKey = fnv1aBytes(&useFastMath, sizeof(useFastMath), hashKey);

                for (id pObj in rawPasses) {
                    if (![pObj isKindOfClass:[NSDictionary class]]) continue;
                    NSString *shaderFile = pObj[@"shader_file"];
                    if (![shaderFile isKindOfClass:[NSString class]] || !shaderFile.length) continue;
                    if (libraries[shaderFile] || [failedShaderFiles containsObject:shaderFile]) continue;
                    NSString *fullShaderPath = [packDir stringByAppendingPathComponent:shaderFile];
                    NSString *src = [NSString stringWithContentsOfFile:fullShaderPath encoding:NSUTF8StringEncoding error:nil];
                    if (!src.length) {
                        writePackErrorLog(info.packId, [NSString stringWithFormat:@"Missing shader file '%@' (bypassing pass)", shaderFile]);
                        [failedShaderFiles addObject:shaderFile];
                        continue;
                    }
                    if (isUniversalPack && [src containsString:@"_mrtx_atlas_samp"]) {
                        ++materialSites;
                    } else if (isUniversalPack && [src containsString:@"_mrtx_tex_gtexture"]) {
                        std::string material = src.UTF8String;
                        const size_t sites = planb::isolateAtlasSampler(material);
                        if (sites) {
                            materialSites += sites;
                            src = [NSString stringWithUTF8String:material.c_str()];
                        }
                    }
                    NSData *srcData = [src dataUsingEncoding:NSUTF8StringEncoding];
                    hashKey = fnv1aBytes(srcData.bytes, srcData.length, hashKey);

                    NSError *libErr = nil;
                    id<MTLLibrary> lib = [device newLibraryWithSource:src options:opts error:&libErr];
                    if (!lib) {
                        writePackErrorLog(info.packId, [NSString stringWithFormat:@"MSL compile error (%@) (bypassing pass): %@",
                                                        shaderFile, libErr.localizedDescription ?: @"unknown"]);
                        [failedShaderFiles addObject:shaderFile];
                        continue;
                    }
                    libraries[shaderFile] = lib;
                    shaderSources[shaderFile] = src;
                }

                id<MTLBinaryArchive> archive = nil;
                NSURL *archURL = packArchiveURL(hashKey);
                if (@available(iOS 14.0, *)) {
                    @try {
                        if (archURL) {
                            MTLBinaryArchiveDescriptor *ad = [[MTLBinaryArchiveDescriptor alloc] init];
                            if ([[NSFileManager defaultManager] fileExistsAtPath:archURL.path]) {
                                ad.url = archURL;
                            }
                            NSError *ae = nil;
                            archive = [device newBinaryArchiveWithDescriptor:ad error:&ae];
                            if (!archive && ad.url) {
                                [[NSFileManager defaultManager] removeItemAtURL:archURL error:nil];
                                ad.url = nil;
                                archive = [device newBinaryArchiveWithDescriptor:ad error:&ae];
                            }
                        }
                    } @catch (NSException *ex) {
                        archive = nil;
                    }
                }

                id<MTLLibrary> fallbackVSLib = nil;
                BOOL addedToArchive = NO;
                NSUInteger skippedPassCount = 0;
                NSUInteger mrtPassCount = 0;
                uint32_t referencedColortexMask = 0;
                uint32_t writtenSoFarMask = 0;
                uint32_t seedColorMask = 0;
                uint32_t mipmappedColortexMask = 0;
                uint32_t explicitClearFalseMask = 0;
                uint32_t explicitClearTrueMask = 0;
                uint32_t colortexMipmapsMask = 0;
                BOOL needsSynthGBuffer = NO;
                BOOL usesOpaqueDepth = NO, usesShadowDepth = NO, usesShadowColor = NO;
                BOOL hasTerrain = NO;

                MTLPixelFormat packColortexFormats[16];
                MTLClearColor packColortexClearColors[16];
                uint16_t explicitClearColorMask = 0;
                for (int i = 0; i < 16; ++i) {
                    packColortexFormats[i] = isUniversalPack ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatRGBA16Float;
                    packColortexClearColors[i] = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
                }
                NSUInteger shadowResolution = 2048;
                BOOL cameraRelativeShadow = NO;
                float shadowDistance = 128.0f;
                float sunPathRotation = 0.0f;
                BOOL shadowHWFilter0 = NO;
                BOOL shadowHWFilter1 = NO;

                // Parse universal v2 colortex formats, clear colors, mipmaps, and shadow metadata.
                if ([manifest isKindOfClass:[NSDictionary class]]) {
                    if (isUniversalPack) {
                        NSDictionary *fmtDict = [manifest[@"colortex_formats"] isKindOfClass:[NSDictionary class]]
                            ? manifest[@"colortex_formats"] : nil;
                        if (fmtDict) {
                            for (NSString *k in fmtDict) {
                                NSInteger ci = parseColortexIndex(k);
                                if (ci >= 0 && ci < 16) {
                                    packColortexFormats[ci] = parsePixelFormat(fmtDict[k]);
                                }
                            }
                        }
                    }
                    NSDictionary *ccDict = [manifest[@"colortex_clear_colors"] isKindOfClass:[NSDictionary class]]
                        ? manifest[@"colortex_clear_colors"] : nil;
                    if (ccDict) {
                        for (NSString *k in ccDict) {
                            NSInteger ci = parseColortexIndex(k);
                            if (ci >= 0 && ci < 16) {
                                parseClearColorValue(ccDict[k], &packColortexClearColors[ci]);
                                explicitClearColorMask |= static_cast<uint16_t>(1u << ci);
                            }
                        }
                    }
                    NSDictionary *mmDict = [manifest[@"colortex_mipmaps"] isKindOfClass:[NSDictionary class]]
                        ? manifest[@"colortex_mipmaps"] : nil;
                    if (mmDict) {
                        for (NSString *k in mmDict) {
                            NSInteger ci = parseColortexIndex(k);
                            if (ci >= 0 && ci < 16 && [mmDict[k] boolValue]) {
                                colortexMipmapsMask |= (1u << (uint32_t)ci);
                            }
                        }
                    }
                    NSDictionary *shDict = [manifest[@"shadow"] isKindOfClass:[NSDictionary class]]
                        ? manifest[@"shadow"] : nil;
                    if (shDict) {
                        cameraRelativeShadow = [shDict[@"camera_relative"] respondsToSelector:@selector(boolValue)] &&
                                               [shDict[@"camera_relative"] boolValue];
                        if ([shDict[@"resolution"] respondsToSelector:@selector(unsignedIntegerValue)]) {
                            NSUInteger r = [shDict[@"resolution"] unsignedIntegerValue];
                            if (r > 0) shadowResolution = r;
                        }
                        if ([shDict[@"distance"] respondsToSelector:@selector(floatValue)]) {
                            float d = [shDict[@"distance"] floatValue];
                            if (d > 0.0f) shadowDistance = d;
                        }
                        if ([shDict[@"sun_path_rotation"] respondsToSelector:@selector(floatValue)]) {
                            sunPathRotation = [shDict[@"sun_path_rotation"] floatValue];
                        }
                        id hwf = shDict[@"hardware_filtering"];
                        if ([hwf isKindOfClass:[NSDictionary class]]) {
                            NSDictionary *hwfDict = (NSDictionary *)hwf;
                            shadowHWFilter0 = [hwfDict[@"shadowtex0"] boolValue];
                            shadowHWFilter1 = [hwfDict[@"shadowtex1"] boolValue];
                        } else if ([hwf respondsToSelector:@selector(boolValue)]) {
                            shadowHWFilter0 = [hwf boolValue];
                            shadowHWFilter1 = [hwf boolValue];
                        }
                    }
                }

                if (isUniversalPack) {
                    if ([optionValues[@"shadowmapresolution"] integerValue] > 0)
                        shadowResolution = std::min<NSUInteger>(2048, [optionValues[@"shadowmapresolution"] unsignedIntegerValue]);
                    if ([optionValues[@"shadowdistance"] floatValue] > 0.f)
                        shadowDistance = [optionValues[@"shadowdistance"] floatValue];
                    if (optionValues[@"sunpathrotation"])
                        sunPathRotation = [optionValues[@"sunpathrotation"] floatValue];
                }
                // Parse explicit colortexN.clear = false / colortexNClear = false from manifest.json.
                if ([manifest isKindOfClass:[NSDictionary class]]) {
                    NSDictionary *clearDict = [manifest[@"colortex_clear"] isKindOfClass:[NSDictionary class]]
                        ? manifest[@"colortex_clear"]
                        : ([manifest[@"clear"] isKindOfClass:[NSDictionary class]] ? manifest[@"clear"] : nil);
                    if (clearDict) {
                        for (NSString *k in clearDict) {
                            NSInteger ci = parseColortexIndex(k);
                            if (ci >= 0 && ci < 16) {
                                uint32_t bit = (1u << (uint32_t)ci);
                                if ([clearDict[k] boolValue]) explicitClearTrueMask |= bit;
                                else explicitClearFalseMask |= bit;
                            }
                        }
                    }
                    NSArray *persistArr = [manifest[@"persistent_colortex"] isKindOfClass:[NSArray class]]
                        ? manifest[@"persistent_colortex"] : nil;
                    for (id pItem in persistArr) {
                        NSInteger ci = -1;
                        if ([pItem isKindOfClass:[NSString class]]) ci = parseColortexIndex((NSString *)pItem);
                        else if ([pItem respondsToSelector:@selector(integerValue)]) ci = [pItem integerValue];
                        if (ci >= 0 && ci < 16) explicitClearFalseMask |= (1u << (uint32_t)ci);
                    }
                }

                // Helper lambda-style scan for GLSL/properties clear=false directives inside pack files.
                auto scanClearDirectives = [&](NSString *text) {
                    if (!text.length) return;
                    static NSRegularExpression *reClear = nil;
                    static dispatch_once_t once;
                    dispatch_once(&once, ^{
                        reClear = [NSRegularExpression regularExpressionWithPattern:
                            @"(colortex\\d+|gcolor|gdepth|gnormal|composite|gaux[1-4])\\s*(?:\\.\\s*clear|Clear)\\s*[:=]\\s*(false|true)"
                            options:NSRegularExpressionCaseInsensitive error:nil];
                    });
                    if (!reClear) return;
                    NSArray<NSTextCheckingResult *> *matches = [reClear matchesInString:text options:0 range:NSMakeRange(0, text.length)];
                    for (NSTextCheckingResult *m in matches) {
                        NSString *name = [text substringWithRange:[m rangeAtIndex:1]];
                        NSString *val = [[text substringWithRange:[m rangeAtIndex:2]] lowercaseString];
                        NSInteger ci = parseColortexIndex(name);
                        if (ci >= 0 && ci < 16) {
                            uint32_t bit = (1u << (uint32_t)ci);
                            if ([val isEqualToString:@"false"]) explicitClearFalseMask |= bit;
                            else explicitClearTrueMask |= bit;
                        }
                    }
                };
                NSString *propsText = [NSString stringWithContentsOfFile:[packDir stringByAppendingPathComponent:@"shaders.properties"]
                                                              encoding:NSUTF8StringEncoding error:nil];
                if (!propsText.length) {
                    propsText = [NSString stringWithContentsOfFile:[packDir stringByAppendingPathComponent:@"shaders/shaders.properties"]
                                                          encoding:NSUTF8StringEncoding error:nil];
                }
                scanClearDirectives(propsText);
                NSMutableArray<NSString *> *compileErrors = [NSMutableArray array];
                // Older Studio versions packaged a partial manifest on GLSL
                // failure. Missing programs never reach Metal PSO creation.
                if (isUniversalPack) {
                    NSData *reportData = [NSData dataWithContentsOfFile:[packDir stringByAppendingPathComponent:@"conversion_report.json"]];
                    id report = reportData ? [NSJSONSerialization JSONObjectWithData:reportData options:0 error:nil] : nil;
                    id entries = [report isKindOfClass:NSDictionary.class] ? report[@"passes"] : nil;
                    if ([entries isKindOfClass:NSArray.class]) {
                        for (id entry in entries) {
                            if (![entry isKindOfClass:NSDictionary.class]) continue;
                            NSString *status = entry[@"status"];
                            if (![status isKindOfClass:NSString.class] || [status isEqualToString:@"converted"]) continue;
                            NSString *reason = [entry[@"error"] isKindOfClass:NSString.class] ? entry[@"error"] : entry[@"reason"];
                            NSString *msg = [NSString stringWithFormat:@"[STUDIO %@] %@ [%@] %@",
                                info.packId, entry[@"name"], status, reason ?: @"no reason in conversion report"];
                            if ([status isEqualToString:@"failed"]) {
                                [compileErrors addObject:msg];
                                writePackErrorLog(info.packId, msg);
                            } else MRTXSessionLogAppend(msg);
                        }
                    }
                }
                NSMutableArray<MRTXCompiledPass *> *compiledPasses = [NSMutableArray arrayWithCapacity:rawPasses.count];
                NSMutableArray<MRTXCompiledPass *> *compiledGeometryPasses = [NSMutableArray array];
                MTLVertexDescriptor *renderChunkVD = isUniversalPack ? makeRenderChunkVertexDescriptor() : nil;
                uint32_t geomWrittenMask = 0;

                for (id pObj in rawPasses) {
                    if (![pObj isKindOfClass:[NSDictionary class]]) {
                        writePackErrorLog(info.packId, @"Invalid program entry in manifest (expected dictionary)");
                        ++skippedPassCount;
                        continue;
                    }
                    NSDictionary *pdDict = (NSDictionary *)pObj;
                    NSString *passName = [pdDict[@"name"] isKindOfClass:[NSString class]] ? pdDict[@"name"] : @"pass";
                    NSString *shaderFile = [pdDict[@"shader_file"] isKindOfClass:[NSString class]] ? pdDict[@"shader_file"] : @"shaders.metal";
                    NSString *fragName = [pdDict[@"fragment_function"] isKindOfClass:[NSString class]] ? pdDict[@"fragment_function"] : nil;
                    BOOL isFinal = [pdDict[@"is_final"] boolValue];
                    NSString *stage = inferPassStage(pdDict, passName, isFinal);
                    BOOL isGeomStage = isUniversalPack && ([stage isEqualToString:@"gbuffers"] || [stage isEqualToString:@"shadow"]);
                    BOOL trianglePull = isGeomStage && [pdDict[@"triangle_pull"] boolValue];
                    NSString *sourceProgram = [pdDict[@"source_program"] isKindOfClass:[NSString class]]
                        ? pdDict[@"source_program"] : passName;
                    NSString *vertName = [pdDict[@"vertex_function"] isKindOfClass:[NSString class]]
                        ? pdDict[@"vertex_function"] : @"mrtx_fullscreen_vs";
                    NSString *vertLayout = [pdDict[@"vertex_layout"] isKindOfClass:[NSString class]]
                        ? [pdDict[@"vertex_layout"] lowercaseString]
                        : (isGeomStage ? @"renderchunk" : @"fullscreen");
                    NSArray<NSString *> *vertInputs = [pdDict[@"vertex_inputs"] isKindOfClass:[NSArray class]]
                        ? pdDict[@"vertex_inputs"] : @[];

                    NSDictionary *blendDict = [pdDict[@"blend"] isKindOfClass:[NSDictionary class]] ? pdDict[@"blend"] : nil;
                    BOOL blendEnabled = blendDict ? [blendDict[@"enabled"] boolValue] : NO;
                    MTLBlendFactor blendSrcRGB = parseBlendFactor(blendDict[@"src_rgb"], MTLBlendFactorSourceAlpha);
                    MTLBlendFactor blendDstRGB = parseBlendFactor(blendDict[@"dst_rgb"], MTLBlendFactorOneMinusSourceAlpha);
                    MTLBlendFactor blendSrcAlpha = parseBlendFactor(blendDict[@"src_alpha"], MTLBlendFactorOne);
                    MTLBlendFactor blendDstAlpha = parseBlendFactor(blendDict[@"dst_alpha"], MTLBlendFactorOneMinusSourceAlpha);
                    NSDictionary *blendBuffersDict = [blendDict[@"buffers"] isKindOfClass:[NSDictionary class]] ? blendDict[@"buffers"] : nil;

                    NSDictionary *alphaDict = [pdDict[@"alpha_test"] isKindOfClass:[NSDictionary class]] ? pdDict[@"alpha_test"] : nil;
                    BOOL hasAlphaTest = alphaDict ? [alphaDict[@"enabled"] boolValue] : NO;
                    float alphaTestRef = (alphaDict && [alphaDict[@"ref"] respondsToSelector:@selector(floatValue)])
                        ? [alphaDict[@"ref"] floatValue] : 0.0f;
                    BOOL depthWriteEnabled = [pdDict[@"depth_write"] respondsToSelector:@selector(boolValue)]
                        ? [pdDict[@"depth_write"] boolValue] : isGeomStage;
                    MTLCullMode cullMode = parseCullMode(pdDict[@"cull"], isGeomStage ? MTLCullModeBack : MTLCullModeNone);
                    uint32_t flipBuffersMask = 0;
                    if ([pdDict[@"flip_buffers"] isKindOfClass:[NSArray class]]) {
                        for (id fbItem in (NSArray *)pdDict[@"flip_buffers"]) {
                            NSInteger ci = -1;
                            if ([fbItem isKindOfClass:[NSString class]]) ci = parseColortexIndex((NSString *)fbItem);
                            else if ([fbItem respondsToSelector:@selector(integerValue)]) ci = [fbItem integerValue];
                            if (ci >= 0 && ci < 16) flipBuffersMask |= (1u << (uint32_t)ci);
                        }
                    }

                    uint32_t noFlipMask = 0;
                    if (isUniversalPack) {
                        NSDictionary *overrides = [pdDict[@"flip_buffers"] isKindOfClass:[NSDictionary class]]
                            ? pdDict[@"flip_buffers"] : nil;
                        readFlipOverrides(propsText, passName, overrides, flipBuffersMask, noFlipMask);
                        if ([pdDict[@"no_flip_buffers"] isKindOfClass:[NSArray class]]) {
                            for (id slot in pdDict[@"no_flip_buffers"]) {
                                if ([slot isKindOfClass:[NSString class]]) noFlipMask |= planb::slotBit((int)parseColortexIndex(slot));
                                else if ([slot isKindOfClass:[NSNumber class]]) noFlipMask |= planb::slotBit([slot intValue]);
                            }
                        }
                    }
                    if (!fragName.length) {
                        NSString *msg = [NSString stringWithFormat:@"Pass '%@' missing fragment_function (bypassed)", passName];
                        [compileErrors addObject:msg];
                        writePackErrorLog(info.packId, msg);
                        skippedPassCount++;
                        continue;
                    }

                    id<MTLLibrary> lib = libraries[shaderFile];
                    if (!lib) {
                        NSString *msg = [NSString stringWithFormat:@"Program %@ skipped: %@ library unavailable (see shader load error)",
                                         passName, shaderFile];
                        [compileErrors addObject:msg];
                        writePackErrorLog(info.packId, msg);
                        skippedPassCount++;
                        continue;
                    }
                    NSError *vsErr = nil;
                    id<MTLFunction> vs = nil;
                    if (isGeomStage) {
                        vs = [lib newFunctionWithName:vertName constantValues:fcv error:&vsErr];
                        if (!vs) {
                            vs = [lib newFunctionWithName:vertName];
                        }
                    } else {
                        vs = [lib newFunctionWithName:@"mrtx_fullscreen_vs"];
                        if (!vs) {
                            if (!fallbackVSLib) {
                                NSString *builtinSrc = [NSString stringWithUTF8String:metalrtx::kPostProcessMSL];
                                fallbackVSLib = [device newLibraryWithSource:builtinSrc options:opts error:nil];
                            }
                            vs = [fallbackVSLib newFunctionWithName:@"mrtx_fullscreen_vs"];
                        }
                    }

                    NSError *fnErr = nil;
                    const bool explicitCutout = hasCutoutConstSlot && [passName.lowercaseString isEqualToString:@"gbuffers_terrain_cutout"];
                    if (explicitCutout) [fcv setConstantValue:&explicitCutout type:MTLDataTypeBool atIndex:63];
                    id<MTLFunction> fs = [lib newFunctionWithName:fragName constantValues:fcv error:&fnErr];
                    if (explicitCutout) {
                        const bool off = false;
                        [fcv setConstantValue:&off type:MTLDataTypeBool atIndex:63];
                    }
                    if (!fs) {
                        fs = [lib newFunctionWithName:fragName];
                    }
                    if (!vs || !fs) {
                        NSString *msg = [NSString stringWithFormat:@"Pass '%@' vs='%@'/fs='%@' error (bypassed): %@",
                                         passName, vertName, fragName,
                                         (vsErr ?: fnErr).localizedDescription ?: @"not found"];
                        [compileErrors addObject:msg];
                        writePackErrorLog(info.packId, msg);
                        skippedPassCount++;
                        continue;
                    }

                    MTLPixelFormat outFmt = parsePixelFormat(pdDict[@"pixel_format"]);
                    NSArray<NSString *> *inNames = [pdDict[@"inputs"] isKindOfClass:[NSArray class]] ? pdDict[@"inputs"] : @[];
                    NSString *outName = [pdDict[@"output"] isKindOfClass:[NSString class]] ? pdDict[@"output"] : passName;
                    NSArray<NSString *> *outTargets = nil;
                    if ([pdDict[@"output_targets"] isKindOfClass:[NSArray class]]) {
                        outTargets = pdDict[@"output_targets"];
                    }
                    if (!outTargets || (!isGeomStage && outTargets.count == 0)) {
                        outTargets = @[isFinal ? @"final" : @"colortex0"];
                    }

                    NSString *srcText = shaderSources[shaderFile];
                    scanClearDirectives(srcText);
                    if ([pdDict[@"clear"] respondsToSelector:@selector(boolValue)] && ![pdDict[@"clear"] boolValue]) {
                        for (NSString *ot in outTargets) {
                            NSInteger ci = parseColortexIndex(ot);
                            if (ci >= 0 && ci < 16) explicitClearFalseMask |= (1u << (uint32_t)ci);
                        }
                    }
                    BOOL isVoidFrag = NO;
                    NSArray<NSNumber *> *parsedSlots = parseMRTColorSlotsFromSource(srcText, fragName, outTargets.count, &isVoidFrag);
                    BOOL shaderUsesMRT = planb::usesAttachmentList((unsigned)parsedSlots.count, parsedSlots.firstObject.unsignedIntValue);
                    if (!isGeomStage && srcText.length > 0 &&
                        [srcText containsString:[NSString stringWithFormat:@"fragment MRTXFragOut %@(", fragName]]) {
                        shaderUsesMRT = YES;
                    }
                    BOOL isMRT = (!isFinal && !isVoidFrag && (shaderUsesMRT || (!isGeomStage && outTargets.count >= 2) || parsedSlots.count >= 2));
                    NSArray<NSNumber *> *mrtSlots = isVoidFrag ? @[] : (isMRT ? parsedSlots : @[@0]);

                    // Determine per-attachment pixel formats:
                    // - format_version == 2 (universal): exact colortexFormats[N] matching colortexPingA/B[N] byte-for-byte.
                    // - format_version == 1 (legacy): preserve existing RGBA16Float pool behavior.
                    auto formatForTargetSlot = [&](NSUInteger targetIdx, NSInteger fallbackSlot) -> MTLPixelFormat {
                        if (!isUniversalPack) {
                            return MTLPixelFormatRGBA16Float;
                        }
                        if (targetIdx < outTargets.count) {
                            NSInteger ci = parseColortexIndex(outTargets[targetIdx]);
                            if (ci >= 0 && ci < 16) return packColortexFormats[ci];
                            if ([stage isEqualToString:@"shadow"]) return MTLPixelFormatRGBA16Float;
                        }
                        if (fallbackSlot >= 0 && fallbackSlot < 16 && ![stage isEqualToString:@"shadow"]) {
                            return packColortexFormats[fallbackSlot];
                        }
                        return MTLPixelFormatRGBA16Float;
                    };

                    BOOL writesColortexPool = (!isFinal && !isMRT && !isVoidFrag && outTargets.count == 1 &&
                                               parseColortexIndex(outTargets.firstObject) >= 0 &&
                                               ![info.packType isEqualToString:@"native_metal"]);
                    MTLPixelFormat passFmt = outFmt;
                    if (!isFinal && writesColortexPool) {
                        passFmt = formatForTargetSlot(0, 0);
                    } else if (isFinal && ![info.packType isEqualToString:@"native_metal"]) {
                        passFmt = isUniversalPack && [pdDict[@"fused_present"] boolValue]
                            ? outFmt : MTLPixelFormatRGBA16Float;
                    }

                    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
                    rpd.label = [NSString stringWithFormat:@"MRTX_Pack_%@_%@", info.packId, passName];
                    rpd.vertexFunction = vs;
                    rpd.fragmentFunction = fs;
                    NSMutableArray<NSString *> *fmtLogNames = isGeomStage ? [NSMutableArray array] : nil;

                    if (isGeomStage) {
                        rpd.vertexDescriptor = trianglePull ? nil : renderChunkVD;
                        rpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                    }

                    uint32_t blendedMask = 0;
                    auto configureBlend = [&](NSUInteger sl, NSUInteger targetIdx, MTLPixelFormat fmt) {
                        NSString *target = targetIdx < outTargets.count ? outTargets[targetIdx] : nil;
                        NSDictionary *cfg = target && [blendBuffersDict[target] isKindOfClass:[NSDictionary class]]
                            ? blendBuffersDict[target] : nil;
                        BOOL enabled = [cfg[@"enabled"] respondsToSelector:@selector(boolValue)]
                            ? [cfg[@"enabled"] boolValue] : blendEnabled;
                        auto att = rpd.colorAttachments[sl];
                        att.blendingEnabled = enabled && !isFloat32PixelFormat(fmt);
                        if (!att.blendingEnabled) return;
                        NSInteger slot = parseColortexIndex(target);
                        blendedMask |= planb::slotBit(slot < 0 ? (int)sl : (int)slot);
                        att.sourceRGBBlendFactor = parseBlendFactor(cfg[@"src_rgb"], blendSrcRGB);
                        att.destinationRGBBlendFactor = parseBlendFactor(cfg[@"dst_rgb"], blendDstRGB);
                        att.sourceAlphaBlendFactor = parseBlendFactor(cfg[@"src_alpha"], blendSrcAlpha);
                        att.destinationAlphaBlendFactor = parseBlendFactor(cfg[@"dst_alpha"], blendDstAlpha);
                    };
                    if (isVoidFrag) {
                        // Depth-only geometry pass (e.g. gbuffers_clouds void / shadow depth-only): 0 color attachments.
                    } else if (isMRT) {
                        NSUInteger targetIdx = 0;
                        for (NSNumber *slNum in mrtSlots) {
                            NSUInteger sl = [slNum unsignedIntegerValue];
                            if (sl < 8) {
                                MTLPixelFormat attFmt = formatForTargetSlot(targetIdx, (NSInteger)sl);
                                rpd.colorAttachments[sl].pixelFormat = attFmt;
                                configureBlend(sl, targetIdx, attFmt);
                                if (fmtLogNames) [fmtLogNames addObject:pixelFormatLogName(attFmt)];
                            }
                            targetIdx++;
                        }
                    } else {
                        MTLPixelFormat attFmt = (isGeomStage && isUniversalPack) ? formatForTargetSlot(0, 0) : passFmt;
                        rpd.colorAttachments[0].pixelFormat = attFmt;
                        if (isGeomStage || (isUniversalPack && !isFinal)) configureBlend(0, 0, attFmt);
                        if (fmtLogNames) [fmtLogNames addObject:pixelFormatLogName(attFmt)];
                        passFmt = attFmt;
                    }
                    if (archive) rpd.binaryArchives = @[archive];

                    NSError *psoErr = nil;
                    id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:rpd error:&psoErr];
                    if (!pso && archive) {
                        // Graceful fallback if BinaryArchive is incompatible on this OS/GPU.
                        rpd.binaryArchives = nil;
                        psoErr = nil;
                        pso = [device newRenderPipelineStateWithDescriptor:rpd error:&psoErr];
                    }
                    if (!pso) {
                        NSString *msg = [NSString stringWithFormat:@"Pass '%@' PSO error (bypassed): %@",
                                         passName, psoErr.localizedDescription ?: @"unknown"];
                        [compileErrors addObject:msg];
                        writePackErrorLog(info.packId, msg);
                        skippedPassCount++;
                        continue;
                    }

                    if (archive && rpd.binaryArchives.count > 0) {
                        @try {
                            if ([archive addRenderPipelineFunctionsWithDescriptor:rpd error:nil]) {
                                addedToArchive = YES;
                            }
                        } @catch (NSException *ex) {
                            NSLog(@"[MetalRTXPack] BinaryArchive add exception: %@", ex);
                        }
                    }

                    // Detect colortexN (0..15) slots sampled with explicit non-zero mip level() so we allocate mips safely.
                    if (srcText.length > 0 && [srcText containsString:@"level("]) {
                        for (int ci = 0; ci < 16; ++ci) {
                            NSString *tok = [NSString stringWithFormat:@"_mrtx_tex_colortex%d.sample(", ci];
                            NSRange searchRange = NSMakeRange(0, srcText.length);
                            while (searchRange.location < srcText.length) {
                                NSRange hit = [srcText rangeOfString:tok options:0 range:searchRange];
                                if (hit.location == NSNotFound) break;
                                NSUInteger end = std::min<NSUInteger>(srcText.length, hit.location + 240);
                                NSString *snippet = [srcText substringWithRange:NSMakeRange(hit.location, end - hit.location)];
                                NSRange semi = [snippet rangeOfString:@";"];
                                if (semi.location != NSNotFound) snippet = [snippet substringToIndex:semi.location];
                                if ([snippet containsString:@"level("] && ![snippet containsString:@"level(0.0)"]) {
                                    mipmappedColortexMask |= (1u << (uint32_t)ci);
                                    break;
                                }
                                searchRange.location = hit.location + tok.length;
                                searchRange.length = srcText.length - searchRange.location;
                            }
                        }
                    }

                    // Track referenced colortex0..15 slots for lazy ping-pong allocation.
                    // Keep geometry writes in geomWrittenMask until M5 wires replay so seedColorMask stays safe.
                    uint32_t passReads = 0, passWrites = 0;
                    if (isUniversalPack && [srcText containsString:@"_mrtx_tex_"]) {
                        inNames = liveTextureInputs(inNames, srcText, fragName);
                        if (isGeomStage) vertInputs = liveTextureInputs(vertInputs, srcText, vertName);
                    }
                    BOOL readsDepth0 = NO;
                    NSArray<NSString *> *allInputs = vertInputs.count ? [inNames arrayByAddingObjectsFromArray:vertInputs] : inNames;
                    for (NSString *inName in allInputs) {
                        NSString *input = inName.lowercaseString;
                        const auto depth = planb::depthSource(input.UTF8String ?: "", planb::Stage::Composite);
                        if (depth == planb::DepthSource::Synced) readsDepth0 = YES;
                        if (depth == planb::DepthSource::Opaque || [input hasPrefix:@"dhdepthtex"]) usesOpaqueDepth = YES;
                        const auto shadow = planb::shadowInput(input.UTF8String ?: "");
                        if (shadow == planb::ShadowInput::Depth) usesShadowDepth = YES;
                        if (shadow == planb::ShadowInput::Color) usesShadowColor = YES;
                        NSInteger ci = parseColortexIndex(inName);
                        if (ci >= 0 && ci < 16) {
                            uint32_t bit = (1u << (uint32_t)ci);
                            passReads |= bit;
                            referencedColortexMask |= bit;
                            if (!isGeomStage && (writtenSoFarMask & bit) == 0) {
                                seedColorMask |= bit;
                            }
                        }
                        if (!isGeomStage) {
                            NSString *lowIn = inName.lowercaseString;
                            if ([lowIn isEqualToString:@"colortex1"] || [lowIn isEqualToString:@"colortex2"] ||
                                [lowIn isEqualToString:@"colortex3"] || [lowIn isEqualToString:@"gdepth"] ||
                                [lowIn isEqualToString:@"gnormal"] || [lowIn isEqualToString:@"composite"]) {
                                needsSynthGBuffer = YES;
                            }
                        }
                    }
                    for (NSString *otName in outTargets) {
                        NSInteger ci = parseColortexIndex(otName);
                        if (ci >= 0 && ci < 16) {
                            uint32_t bit = (1u << (uint32_t)ci);
                            passWrites |= bit;
                            referencedColortexMask |= bit;
                            if (isGeomStage) geomWrittenMask |= bit;
                            else writtenSoFarMask |= bit;
                        }
                    }
                    if (isMRT) {
                        mrtPassCount++;
                        NSUInteger slotIdx = 0;
                        for (NSNumber *slNum in mrtSlots) {
                            NSInteger sl = [slNum integerValue];
                            BOOL overridden = (slotIdx < outTargets.count && parseColortexIndex(outTargets[slotIdx]) >= 0);
                            if (sl >= 0 && sl < 16 && !overridden && ![stage isEqualToString:@"shadow"]) {
                                uint32_t bit = (1u << (uint32_t)sl);
                                passWrites |= bit;
                                referencedColortexMask |= bit;
                                if (isGeomStage) geomWrittenMask |= bit;
                                else writtenSoFarMask |= bit;
                            }
                            slotIdx++;
                        }
                    }

                    MRTXCompiledPass *cp = [[MRTXCompiledPass alloc] init];
                    cp.name = passName;
                    cp.stage = stage;
                    cp.sourceProgram = sourceProgram;
                    cp.vertexFunctionName = vertName;
                    cp.vertexLayout = vertLayout;
                    cp.vertexInputSlots = vertInputs;
                    cp.fragmentFunction = fragName;
                    float sc = [pdDict[@"scale"] respondsToSelector:@selector(floatValue)] ? [pdDict[@"scale"] floatValue] : 1.0f;
                    if (sc <= 0.1f) sc = 1.0f;
                    cp.scale = sc;
                    cp.inputNames = inNames;
                    cp.outputName = outName;
                    cp.outputTargets = outTargets;
                    cp.mrtColorSlots = mrtSlots;
                    cp.isMRT = isMRT;
                    cp.isVoidFragment = isVoidFrag;
                    cp.outputPixelFormat = isVoidFrag
                        ? MTLPixelFormatInvalid
                        : (isMRT ? formatForTargetSlot(0, mrtSlots.count ? [mrtSlots[0] integerValue] : 0) : passFmt);
                    cp.isFinal = isFinal;
                    cp.fusedPresent = isFinal && isUniversalPack && [pdDict[@"fused_present"] boolValue];
                    cp.blendEnabled = blendEnabled;
                    cp.blendSrcRGB = blendSrcRGB;
                    cp.blendDstRGB = blendDstRGB;
                    cp.blendSrcAlpha = blendSrcAlpha;
                    cp.blendDstAlpha = blendDstAlpha;
                    cp.hasAlphaTest = hasAlphaTest;
                    cp.alphaTestRef = alphaTestRef;
                    cp.depthWriteEnabled = depthWriteEnabled;
                    cp.cullMode = cullMode;
                    cp.flipBuffersMask = flipBuffersMask;
                    cp.noFlipMask = noFlipMask;
                    cp.trianglePull = trianglePull;
                    cp.actorStream = trianglePull && [pdDict[@"actor_stream"] boolValue];
                    cp.materialView = [pdDict[@"material_view"] boolValue];
                    cp.baseLevelOnly = isUniversalPack && !isGeomStage && sc == 1.0f &&
                        planb::baseLevelPostReads(srcText.UTF8String ?: "");
                    cp.writeMask = passWrites;
                    cp.readMask = passReads;
                    cp.readsDepth0 = readsDepth0;
                    cp.blendedMask = blendedMask;
                    cp.transientOutput = isUniversalPack && writesColortexPool && !cp.isMRT && !isFinal &&
                        sc < 1.f && [pdDict[@"transient_output"] boolValue];
                    cp.usesPool = isUniversalPack && writesColortexPool && !cp.transientOutput;
                    if (isGeomStage && [passName.lowercaseString isEqualToString:@"gbuffers_terrain"]) hasTerrain = YES;
                    if (isUniversalPack && !isGeomStage) referencedColortexMask |= flipBuffersMask;
                    cp.pipelineState = pso;

                    if (isGeomStage) {
                        [compiledGeometryPasses addObject:cp];
                        MRTXPackManagerLogDebug([NSString stringWithFormat:
                            @"Universal GBuffer PSO: %@ vs=%@ fs=%@ mrt=%lu formats=[%@]",
                            passName, vertName, fragName,
                            (unsigned long)mrtSlots.count,
                            fmtLogNames.count ? [fmtLogNames componentsJoinedByString:@", "] : @"depth_only"]);

                        // Build a specialized cutout PSO (fc63=true) from gbuffers_terrain when the pack
                        // does not supply a separate gbuffers_terrain_cutout shader.
                        if (hasCutoutConstSlot &&
                            [passName.lowercaseString isEqualToString:@"gbuffers_terrain"] &&
                            [srcText containsString:@"[[function_constant(63)]]"]) {
                            BOOL hasExplicitCutout = NO;
                            for (id rawCheck in rawPasses) {
                                if ([rawCheck isKindOfClass:[NSDictionary class]]) {
                                    NSString *rn = rawCheck[@"name"];
                                    if ([rn isKindOfClass:[NSString class]] &&
                                        [rn.lowercaseString isEqualToString:@"gbuffers_terrain_cutout"]) {
                                        hasExplicitCutout = YES;
                                        break;
                                    }
                                }
                            }
                            if (!hasExplicitCutout) {
                                bool cutoutOn = true;
                                [fcv setConstantValue:&cutoutOn type:MTLDataTypeBool atIndex:63];
                                NSError *cutFnErr = nil;
                                id<MTLFunction> fsCutout = [lib newFunctionWithName:fragName constantValues:fcv error:&cutFnErr];
                                cutoutOn = false;
                                [fcv setConstantValue:&cutoutOn type:MTLDataTypeBool atIndex:63];
                                if (fsCutout) {
                                    rpd.fragmentFunction = fsCutout;
                                    rpd.label = [NSString stringWithFormat:@"MRTX_Pack_%@_gbuffers_terrain_cutout", info.packId];
                                    if (archive) rpd.binaryArchives = @[archive];
                                    NSError *cutPsoErr = nil;
                                    id<MTLRenderPipelineState> psoCutout = [device newRenderPipelineStateWithDescriptor:rpd error:&cutPsoErr];
                                    if (!psoCutout && archive) {
                                        rpd.binaryArchives = nil;
                                        cutPsoErr = nil;
                                        psoCutout = [device newRenderPipelineStateWithDescriptor:rpd error:&cutPsoErr];
                                    }
                                    if (psoCutout) {
                                        if (archive && rpd.binaryArchives.count > 0) {
                                            @try {
                                                if ([archive addRenderPipelineFunctionsWithDescriptor:rpd error:nil]) {
                                                    addedToArchive = YES;
                                                }
                                            } @catch (NSException *ex) {
                                                NSLog(@"[MetalRTXPack] BinaryArchive cutout add exception: %@", ex);
                                            }
                                        }
                                        MRTXCompiledPass *cutCP = [[MRTXCompiledPass alloc] init];
                                        cutCP.name = @"gbuffers_terrain_cutout";
                                        cutCP.stage = stage;
                                        cutCP.sourceProgram = sourceProgram;
                                        cutCP.vertexFunctionName = vertName;
                                        cutCP.vertexLayout = vertLayout;
                                        cutCP.vertexInputSlots = vertInputs;
                                        cutCP.fragmentFunction = fragName;
                                        cutCP.scale = cp.scale;
                                        cutCP.inputNames = inNames;
                                        cutCP.outputName = outName;
                                        cutCP.outputTargets = outTargets;
                                        cutCP.mrtColorSlots = mrtSlots;
                                        cutCP.isMRT = isMRT;
                                        cutCP.isVoidFragment = isVoidFrag;
                                        cutCP.outputPixelFormat = cp.outputPixelFormat;
                                        cutCP.isFinal = NO;
                                        cutCP.blendEnabled = blendEnabled;
                                        cutCP.blendSrcRGB = blendSrcRGB;
                                        cutCP.blendDstRGB = blendDstRGB;
                                        cutCP.blendSrcAlpha = blendSrcAlpha;
                                        cutCP.blendDstAlpha = blendDstAlpha;
                                        cutCP.hasAlphaTest = YES;
                                        cutCP.alphaTestRef = 0.5f;
                                        cutCP.depthWriteEnabled = depthWriteEnabled;
                                        cutCP.cullMode = cullMode;
                                        cutCP.flipBuffersMask = flipBuffersMask;
                                        cutCP.noFlipMask = noFlipMask;
                                        cutCP.trianglePull = trianglePull;
                                        cutCP.materialView = cp.materialView;
                                        cutCP.writeMask = passWrites;
                                        cutCP.readMask = passReads;
                                        cutCP.readsDepth0 = readsDepth0;
                                        cutCP.blendedMask = blendedMask;
                                        cutCP.pipelineState = psoCutout;
                                        [compiledGeometryPasses addObject:cutCP];
                                        MRTXPackManagerLogDebug([NSString stringWithFormat:
                                            @"Universal GBuffer PSO: gbuffers_terrain_cutout (fc63=true) vs=%@ fs=%@ mrt=%lu formats=[%@]",
                                            vertName, fragName,
                                            (unsigned long)mrtSlots.count,
                                            fmtLogNames.count ? [fmtLogNames componentsJoinedByString:@", "] : @"depth_only"]);
                                    } else {
                                        ++skippedPassCount;
                                        writePackErrorLog(info.packId, [NSString stringWithFormat:@"Cutout PSO error for gbuffers_terrain: %@",
                                                                        cutPsoErr.localizedDescription ?: @"unknown"]);
                                    }
                                } else {
                                    ++skippedPassCount;
                                    writePackErrorLog(info.packId, [NSString stringWithFormat:@"Cutout fn error for gbuffers_terrain: %@",
                                                                    cutFnErr.localizedDescription ?: @"unknown"]);
                                }
                            }
                        }
                    } else {
                        [compiledPasses addObject:cp];
                    }
                }
                (void)geomWrittenMask;

                if (compiledPasses.count == 0 && compiledGeometryPasses.count == 0) {
                    writePackErrorLog(info.packId, @"All passes failed to compile; keeping built-in/previous pipeline.");
                    [self emitStatus:@"Error: MSL compile failed" compiling:NO hasError:YES];
                    return;
                }

                if (addedToArchive && archive && archURL) {
                    @try {
                        [archive serializeToURL:archURL error:nil];
                    } @catch (NSException *ex) {
                        NSLog(@"[MetalRTXPack] BinaryArchive serialize exception: %@", ex);
                    }
                }

                // Always allocate synthetic G-buffer contract slots (sceneColor/lightmap/normal/material)
                // when a converted pack reads G-buffer channels.
                BOOL useSynth = !hasTerrain && needsSynthGBuffer && ![info.packType isEqualToString:@"native_metal"];
                if (useSynth) {
                    referencedColortexMask |= 0x07u;
                    MRTXGBufferContract *gcRef = info.gbufferContract;
                    if (gcRef) {
                        if (gcRef.sceneColorSlot >= 0 && gcRef.sceneColorSlot < 16) referencedColortexMask |= (1u << (uint32_t)gcRef.sceneColorSlot);
                        if (gcRef.lightmapSlot >= 0 && gcRef.lightmapSlot < 16)   referencedColortexMask |= (1u << (uint32_t)gcRef.lightmapSlot);
                        if (gcRef.normalSlot >= 0 && gcRef.normalSlot < 16)       referencedColortexMask |= (1u << (uint32_t)gcRef.normalSlot);
                        if (gcRef.materialSlot >= 0 && gcRef.materialSlot < 16)   referencedColortexMask |= (1u << (uint32_t)gcRef.materialSlot);
                    }
                }

                // Load bundled 2D & 3D LUT textures cleanly; fall back to 1x1 / 1x1x1 neutral textures.
                id<MTLTexture> fb2D = makeFallback2DLUT(device);
                id<MTLTexture> fb3D = makeFallback3DLUT(device);
                NSMutableDictionary<NSString *, id<MTLTexture>> *lutTexMap = [NSMutableDictionary dictionary];
                NSMutableArray<NSString *> *lutLogLines = [NSMutableArray array];
                NSUInteger loadedLUTCount = 0;
                for (MRTXLUTInfo *lut in info.luts) {
                    if (!lut.samplerName.length) continue;
                    id<MTLTexture> loaded = nil;
                    NSString *resolvedPath = @"";
                    BOOL fileExists = NO;
                    if (isSafeRelativeAssetPath(lut.path)) {
                        NSString *cand1 = [packDir stringByAppendingPathComponent:lut.path];
                        NSString *cand2 = [packDir stringByAppendingPathComponent:[@"textures" stringByAppendingPathComponent:lut.path.lastPathComponent]];
                        if ([[NSFileManager defaultManager] fileExistsAtPath:cand1]) {
                            resolvedPath = cand1;
                            fileExists = YES;
                        } else if (lut.path.lastPathComponent.length && [[NSFileManager defaultManager] fileExistsAtPath:cand2]) {
                            resolvedPath = cand2;
                            fileExists = YES;
                        } else {
                            resolvedPath = cand1;
                        }
                        if (fileExists) {
                            NSString *ext = resolvedPath.pathExtension.lowercaseString;
                            NSString *lbl = [NSString stringWithFormat:@"MRTX_LUT_%@", lut.samplerName];
                            if ([ext isEqualToString:@"png"]) {
                                loaded = loadPNGLut2D(device, resolvedPath, lbl);
                            } else if ([ext isEqualToString:@"dat"]) {
                                loaded = loadRawDatLUT(device, resolvedPath, lut, lbl);
                            }
                        }
                    } else {
                        resolvedPath = lut.path ?: @"(unsafe/empty)";
                    }
                    if (loaded) {
                        lutTexMap[lut.samplerName] = loaded;
                        loadedLUTCount++;
                        [lutLogLines addObject:[NSString stringWithFormat:@"    - %@ (%@): LOADED (%lux%lu) from %@",
                                                lut.samplerName, lut.dimension ?: @"2d",
                                                (unsigned long)loaded.width, (unsigned long)loaded.height,
                                                resolvedPath]];
                    } else {
                        BOOL is3D = [lut.dimension isEqualToString:@"3d"];
                        id<MTLTexture> fb = is3D ? fb3D : fb2D;
                        if (fb) lutTexMap[lut.samplerName] = fb;
                        BOOL isBuiltinMC = [lut.path hasPrefix:@"minecraft:"];
                        NSString *statusTag = isBuiltinMC ? @"BUILTIN_FALLBACK" : (fileExists ? @"DECODE_FAILED" : @"MISSING");
                        MRTXSessionLogAppend([NSString stringWithFormat:@"[LUT_FALLBACK %@] %@ %@ at %@", info.packId, lut.samplerName, statusTag, resolvedPath]);
                        [lutLogLines addObject:[NSString stringWithFormat:@"    - %@ (%@): %@ at %@",
                                                lut.samplerName, lut.dimension ?: @"2d",
                                                statusTag, resolvedPath]];
                        if (!isBuiltinMC) {
                            MRTXPackManagerLogDebug([NSString stringWithFormat:@"lut_fallback id=%@ sampler=%@ status=%@ path=%@ dim=%@",
                                                     info.packId, lut.samplerName, statusTag, lut.path ?: @"", lut.dimension ?: @"2d"]);
                        }
                    }
                }

                // Build persistent (clear=false) temporal/history buffer mask for non-contract slots:
                // 1) Explicit manifest / shaders.properties / GLSL clear=false directives, PLUS
                // 2) Automatic feedback detection (slots read before write AND written in the same pack),
                //    unless explicitly overridden to clear=true in manifest.
                uint32_t contractMask = 0;
                if (useSynth) {
                    MRTXGBufferContract *gcRef2 = info.gbufferContract;
                    if (gcRef2) {
                        if (gcRef2.sceneColorSlot >= 0 && gcRef2.sceneColorSlot < 16) contractMask |= (1u << (uint32_t)gcRef2.sceneColorSlot);
                        if (gcRef2.lightmapSlot >= 0 && gcRef2.lightmapSlot < 16)   contractMask |= (1u << (uint32_t)gcRef2.lightmapSlot);
                        if (gcRef2.normalSlot >= 0 && gcRef2.normalSlot < 16)       contractMask |= (1u << (uint32_t)gcRef2.normalSlot);
                        if (gcRef2.materialSlot >= 0 && gcRef2.materialSlot < 16)   contractMask |= (1u << (uint32_t)gcRef2.materialSlot);
                    }
                }
                uint32_t autoFeedbackMask = (seedColorMask & writtenSoFarMask) & ~contractMask;
                // A clear=false history may have no surviving sampler in the current profile.
                if (isUniversalPack) referencedColortexMask |= explicitClearFalseMask & ~explicitClearTrueMask;
                uint32_t persistentColortexMask = isUniversalPack
                    ? planb::persistentSlots(referencedColortexMask, explicitClearFalseMask, explicitClearTrueMask)
                    : ((explicitClearFalseMask | autoFeedbackMask) & ~explicitClearTrueMask) & ~contractMask;
                persistentColortexMask &= referencedColortexMask;
                uint32_t colortexClearMask = (0xFFFFu & ~explicitClearFalseMask) | explicitClearTrueMask;

                MRTXCompiledPack *compiled = [[MRTXCompiledPack alloc] init];
                compiled.info = info;
                compiled.formatVersion = info.formatVersion;
                compiled.isUniversalPack = isUniversalPack;
                compiled.usesOpaqueDepth = usesOpaqueDepth;
                compiled.usesShadowDepth = usesShadowDepth;
                compiled.usesShadowColor = usesShadowColor;
                compiled.explicitClearColorMask = explicitClearColorMask;
                compiled.passes = compiledPasses;
                compiled.geometryPasses = compiledGeometryPasses;
                for (int i = 0; i < 16; ++i) {
                    compiled->colortexFormats[i] = packColortexFormats[i];
                    compiled->colortexClearColors[i] = packColortexClearColors[i];
                }
                compiled.colortexClearMask = colortexClearMask;
                compiled.colortexMipmapsMask = colortexMipmapsMask;
                compiled.shadowResolution = shadowResolution;
                compiled.shadowsDisabled = isUniversalPack && optionValues[@"shadow"] && ![optionValues[@"shadow"] boolValue];
                compiled.skipCutoutCasters = isUniversalPack && (shadowResolution <= 1024 || compiled.shadowsDisabled);
                compiled.cameraRelativeShadow = cameraRelativeShadow;
                NSDictionary *materials = [manifest[@"renderchunk_materials"] isKindOfClass:NSDictionary.class]
                    ? manifest[@"renderchunk_materials"] : nil;
                auto layerID = [&](NSString *layer) -> int32_t {
                    NSNumber *value = materials[layer];
                    return [value isKindOfClass:NSNumber.class] ? value.intValue : -1;
                };
                compiled.solidMaterial = layerID(@"solid");
                compiled.cutoutMaterial = layerID(@"cutout");
                compiled.translucentMaterial = layerID(@"translucent");
                if (isUniversalPack && hasTerrain)
                    MRTXSessionLogAppend([NSString stringWithFormat:@"[RENDERCHUNK %@] mc_Entity P02=%d P03=%d P10=%d (-1 = unmapped layer)",
                        info.packId, compiled.solidMaterial, compiled.cutoutMaterial, compiled.translucentMaterial]);
                compiled.shadowDistance = shadowDistance;
                compiled.sunPathRotation = sunPathRotation;
                compiled.shadowHardwareFiltering0 = shadowHWFilter0;
                compiled.shadowHardwareFiltering1 = shadowHWFilter1;

                BOOL hasCompiledGBuf = NO;
                for (MRTXCompiledPass *gp in compiledGeometryPasses) {
                    NSString *lowName = gp.name.lowercaseString;
                    if ([gp.stage isEqualToString:@"gbuffers"]) hasCompiledGBuf = YES;
                    if ([lowName isEqualToString:@"shadow"]) compiled.shadowPass = gp;
                    else if ([lowName isEqualToString:@"gbuffers_terrain"]) compiled.gbuffersTerrainPass = gp;
                    else if ([lowName isEqualToString:@"gbuffers_terrain_cutout"]) compiled.gbuffersTerrainCutoutPass = gp;
                    else if ([lowName isEqualToString:@"gbuffers_water"]) compiled.gbuffersWaterPass = gp;
                    else if ([lowName isEqualToString:@"gbuffers_entities"]) compiled.gbuffersEntitiesPass = gp;
                    else if ([lowName isEqualToString:@"gbuffers_skybasic"]) compiled.gbuffersSkyBasicPass = gp;
                }
                compiled.hasCompiledGBuffers = hasCompiledGBuf;
                if (isUniversalPack && !compiled.gbuffersTerrainPass.pipelineState) {
                    writePackErrorLog(info.packId, @"No usable gbuffers_terrain program. Universal replay disabled. Check conversion_report.json and PSO diagnostics.");
                } else if (compiled.gbuffersTerrainPass.pipelineState) {
                    if (!compiled.gbuffersTerrainCutoutPass.pipelineState)
                        writePackErrorLog(info.packId, @"P03 inherits terrain: no cutout program or usable FC63 specialization");
                    if (!compiled.gbuffersWaterPass.pipelineState)
                        writePackErrorLog(info.packId, @"P10 inherits terrain: no usable gbuffers_water program");
                }

                compiled.referencedColortexMask = referencedColortexMask;
                compiled.seedColorMask = seedColorMask;
                compiled.mipmappedColortexMask = (mipmappedColortexMask | colortexMipmapsMask);
                compiled.persistentColortexMask = persistentColortexMask;
                compiled.persistentClearedMask = 0;
                compiled.persistentPingFlipMask = 0;
                compiled.lastDimensionId = -999;
                compiled.needsSynthGBuffer = useSynth;
                compiled.fastMathUsed = useFastMath;
                compiled.mrtPassCount = mrtPassCount;
                compiled.skippedPassCount = skippedPassCount;
                compiled.lutCount = info.luts.count;
                BOOL hasFinal = NO;
                for (MRTXCompiledPass *cp in compiledPasses) {
                    if (cp.isFinal) { hasFinal = YES; break; }
                }
                compiled.hasFinalPass = hasFinal;
                compiled.colortexPingA = [NSMutableArray arrayWithCapacity:16];
                compiled.colortexPingB = [NSMutableArray arrayWithCapacity:16];
                for (int i = 0; i < 16; ++i) {
                    [compiled.colortexPingA addObject:[NSNull null]];
                    [compiled.colortexPingB addObject:[NSNull null]];
                }
                compiled.lutTextures = lutTexMap;
                compiled.fallbackLUT2D = fb2D;
                compiled.fallbackLUT3D = fb3D;
                compiled.ready = YES;

                MRTXCompiledPack *previousPack = nil;
                BOOL swapped = NO;
                os_unfair_lock_lock(&self->_lock);
                if (myGen == self->_compileGen && [self.selectedPackId isEqualToString:info.packId]) {
                    compiled.compileToken = ++g_compiledPackSeq;
                    if (isUniversalPack) {
                        // A live slider can move while a profile is compiling.
                        if (self.optionValues[@"sunpathrotation"])
                            compiled.sunPathRotation = [self.optionValues[@"sunpathrotation"] floatValue];
                        if ([self.optionValues[@"shadowdistance"] floatValue] > 0)
                            compiled.shadowDistance = [self.optionValues[@"shadowdistance"] floatValue];
                    }
                    previousPack = self.compiledPack;
                    self.compiledPack = compiled;
                    swapped = YES;
                }
                os_unfair_lock_unlock(&self->_lock);

                // Explicitly drop previous pack's ping-pong pool & LUTs to prevent Jetsam on 6 GB iPad A16.
                if (swapped && previousPack && previousPack != compiled) {
                    previousPack.colortexPingA = nil;
                    previousPack.colortexPingB = nil;
                    previousPack.lutTextures = nil;
                    previousPack.passes = nil;
                    previousPack.geometryPasses = nil;
                    previousPack.gbuffersTerrainPass = nil;
                    previousPack.gbuffersTerrainCutoutPass = nil;
                    previousPack.gbuffersWaterPass = nil;
                    previousPack.gbuffersEntitiesPass = nil;
                    previousPack.gbuffersSkyBasicPass = nil;
                    previousPack.shadowPass = nil;
                }

                if (swapped) {
                    if (![info.packType isEqualToString:@"native_metal"] && info.gbufferContract) {
                        MetalRTXMenuApplyPackDefaults(info.packId, info.gbufferContract.recommendedExposure, info.gbufferContract.preferSoftTonemap);
                    }
                    double elapsedMs = (CACurrentMediaTime() - t0) * 1000.0;
                    NSUInteger fallbackLUTCount = (info.luts.count >= loadedLUTCount)
                        ? (info.luts.count - loadedLUTCount) : 0;
                    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_lut_loaded id=%@ loaded=%lu/%lu fallback=%lu",
                                             info.packId,
                                             (unsigned long)loadedLUTCount,
                                             (unsigned long)info.luts.count,
                                             (unsigned long)fallbackLUTCount]);
                    NSMutableArray<NSString *> *persistNames = [NSMutableArray array];
                    for (int pi = 0; pi < 16; ++pi) {
                        if ((persistentColortexMask & (1u << (uint32_t)pi)) != 0) {
                            [persistNames addObject:[NSString stringWithFormat:@"C%d", pi]];
                        }
                    }
                    NSString *persistStr = persistNames.count ? [persistNames componentsJoinedByString:@", "] : @"none";
                    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_compiled id=%@ fmtV=%ld univ=%d profile=%@ passes=%lu geom=%lu mrt=%lu luts=%lu(%lu loaded) skipped=%lu hasFinal=%d fastMath=%d poolMask=0x%04x seedMask=0x%04x mipMask=0x%04x clearMask=0x%04x persistMask=0x%04x persistent=[%@] shadow=%lu/%.0f/%.1f synth=%d ms=%.1f",
                                             info.packId, (long)compiled.formatVersion, isUniversalPack ? 1 : 0, profLabel,
                                             (unsigned long)compiledPasses.count,
                                             (unsigned long)compiledGeometryPasses.count,
                                             (unsigned long)mrtPassCount,
                                             (unsigned long)info.luts.count,
                                             (unsigned long)loadedLUTCount,
                                             (unsigned long)skippedPassCount,
                                             hasFinal ? 1 : 0,
                                             useFastMath ? 1 : 0,
                                             referencedColortexMask,
                                             seedColorMask,
                                             compiled.mipmappedColortexMask,
                                             colortexClearMask,
                                             persistentColortexMask,
                                             persistStr,
                                             (unsigned long)shadowResolution,
                                             shadowDistance,
                                             sunPathRotation,
                                             useSynth ? 1 : 0,
                                             elapsedMs]);

                    NSMutableString *blk = [NSMutableString string];
                    [blk appendString:@"\n============================================================\n"];
                    [blk appendFormat:@"[%@] [PACK] id=%@ name=%@ version=%@ profile=%@ type=%@ target=%@ fmtV=%ld univ=%d token=%llu\n",
                                      [NSDate date], info.packId, info.name ?: info.packId,
                                      info.version ?: @"?", profLabel, info.packType ?: @"?",
                                      info.runtimeTarget ?: @"v0.6",
                                      (long)compiled.formatVersion,
                                      isUniversalPack ? 1 : 0,
                                      (unsigned long long)compiled.compileToken];
                    MRTXGBufferContract *gcLog = info.gbufferContract;
                    [blk appendFormat:@"  fastMath=%d poolMask=0x%04x seedMask=0x%04x mipMask=0x%04x persistent (clear=false)=0x%04x [%@] synth=%d mrtPasses=%lu skipped=%lu hasFinal=%d compileMs=%.1f\n",
                                      useFastMath ? 1 : 0,
                                      referencedColortexMask, seedColorMask, mipmappedColortexMask,
                                      persistentColortexMask, persistStr,
                                      useSynth ? 1 : 0, (unsigned long)mrtPassCount,
                                      (unsigned long)skippedPassCount, hasFinal ? 1 : 0, elapsedMs];
                    if (gcLog) {
                        [blk appendFormat:@"  gbufferContract%@: scene=%ld norm=%ld(%@) lm=%ld(%@) mat=%ld recExp=%.2f softTM=%d\n",
                                          isUniversalPack ? @" (legacy synth only, unused in universal)" : @"",
                                          (long)gcLog.sceneColorSlot, (long)gcLog.normalSlot, gcLog.normalEncoding ?: @"view_01",
                                          (long)gcLog.lightmapSlot, gcLog.lightmapChannels ?: @"rg", (long)gcLog.materialSlot,
                                          gcLog.recommendedExposure, gcLog.preferSoftTonemap ? 1 : 0];
                    }
                    if (compileErrors.count > 0) {
                        [blk appendFormat:@"  compileErrors (%lu):\n", (unsigned long)compileErrors.count];
                        for (NSString *ce in compileErrors) {
                            [blk appendFormat:@"    ! %@\n", ce];
                        }
                    } else {
                        [blk appendString:@"  compileErrors: none\n"];
                    }
                    [blk appendFormat:@"  LUTs (%lu/%lu):\n",
                                      (unsigned long)loadedLUTCount, (unsigned long)info.luts.count];
                    if (lutLogLines.count > 0) {
                        for (NSString *ll in lutLogLines) [blk appendFormat:@"%@\n", ll];
                    } else {
                        [blk appendString:@"    (none)\n"];
                    }
                    [blk appendFormat:@"  Geometry/Shadow Passes (%lu):\n", (unsigned long)compiledGeometryPasses.count];
                    if (compiledGeometryPasses.count > 0) {
                        for (NSUInteger gi = 0; gi < compiledGeometryPasses.count; ++gi) {
                            MRTXCompiledPass *gp = compiledGeometryPasses[gi];
                            NSMutableArray<NSString *> *gFmts = [NSMutableArray array];
                            for (NSUInteger ti = 0; ti < gp.mrtColorSlots.count; ++ti) {
                                NSInteger ci = (ti < gp.outputTargets.count) ? parseColortexIndex(gp.outputTargets[ti]) : -1;
                                MTLPixelFormat gf = (ci >= 0 && ci < 16) ? packColortexFormats[ci] : gp.outputPixelFormat;
                                [gFmts addObject:pixelFormatLogName(gf)];
                            }
                            BOOL isCutoutSpec = (gp.hasAlphaTest && [gp.name isEqualToString:@"gbuffers_terrain_cutout"]);
                            [blk appendFormat:@"    [G%lu] %@ vs=%@ fs=%@ mrt=%lu formats=[%@] fc63=%d outputs=[%@] status=%@\n",
                                              (unsigned long)gi, gp.name ?: @"?",
                                              gp.vertexFunctionName ?: @"?", gp.fragmentFunction ?: @"?",
                                              (unsigned long)gp.mrtColorSlots.count,
                                              gFmts.count ? [gFmts componentsJoinedByString:@", "] : @"depth_only",
                                              isCutoutSpec ? 1 : 0,
                                              [gp.outputTargets componentsJoinedByString:@", "],
                                              gp.pipelineState ? @"OK" : @"NIL"];
                        }
                    } else {
                        [blk appendString:@"    (none)\n"];
                    }
                    [blk appendFormat:@"  Passes (%lu):\n", (unsigned long)compiledPasses.count];
                    for (NSUInteger pi = 0; pi < compiledPasses.count; ++pi) {
                        MRTXCompiledPass *cp = compiledPasses[pi];
                        [blk appendFormat:@"    [%lu] %@ fn=%@ mrt=%d(%lu) scale=%.2f isFinal=%d inputs=[%@] outputs=[%@] status=%@\n",
                                          (unsigned long)pi, cp.name, cp.fragmentFunction,
                                          cp.isMRT ? 1 : 0, (unsigned long)cp.mrtColorSlots.count,
                                          cp.scale, cp.isFinal ? 1 : 0,
                                          [cp.inputNames componentsJoinedByString:@", "],
                                          [cp.outputTargets componentsJoinedByString:@", "],
                                          cp.pipelineState ? @"OK" : @"NIL"];
                    }
                if (hasTerrain) [blk appendFormat:@"  [PLANB_MATERIAL] isolatedAtlasSites=%lu opaqueDepth=%d shadowDepth=%d shadowColor=%d\n",
                    (unsigned long)materialSites, usesOpaqueDepth, usesShadowDepth, usesShadowColor];
                MRTXSessionLogAppend(blk);

                    [self emitStatus:formatTelemetryStatus(compiled, profLabel) compiling:NO hasError:NO];
                }
            } @catch (NSException *ex) {
                writePackErrorLog(info.packId, [NSString stringWithFormat:@"Exception: %@", ex]);
                [self emitStatus:@"Error: pack compile exception" compiling:NO hasError:YES];
            }
        }
    });
}

- (BOOL)ensureTargetsForCompiledPack:(MRTXCompiledPack *)pack
                              device:(id<MTLDevice>)device
                               baseW:(NSUInteger)baseW
                               baseH:(NSUInteger)baseH
                         finalFormat:(MTLPixelFormat)finalFormat {
    if (!pack || !pack.ready || !device) return NO;

    BOOL needPassRTs = (pack.baseW != baseW || pack.baseH != baseH);
    if (!needPassRTs) {
        for (MRTXCompiledPass *cp in pack.passes) {
            if (!cp.isMRT && !cp.usesPool && !cp.renderTargetTex) { needPassRTs = YES; break; }
        }
    }
    if (needPassRTs) {
        for (MRTXCompiledPass *cp in pack.passes) {
            if (cp.isMRT || cp.usesPool) {
                cp.renderTargetTex = nil; // Both single and multiple attachments use the same pool.
                continue;
            }
            NSUInteger tw = (NSUInteger)((double)baseW * (double)cp.scale + 0.5);
            NSUInteger th = (NSUInteger)((double)baseH * (double)cp.scale + 0.5);
            if (tw < 1) tw = 1;
            if (th < 1) th = 1;
            MTLPixelFormat fmt = cp.outputPixelFormat;
            NSString *lbl = [NSString stringWithFormat:@"MRTX_PackRT_%@", cp.outputName];
            cp.renderTargetTex = makePackPrivateTexture(device, tw, th, fmt, lbl);
            if (!cp.renderTargetTex) return NO;
        }
        pack.baseW = baseW;
        pack.baseH = baseH;
    }

    // Lazy 16-slot colortex0..colortex15 ping-pong pool using exact declared MTLPixelFormat
    // (RGBA16Float for format_version == 1 legacy packs; exact manifest formats for universal v2).
    // Recreates targets if resolution OR any slot's pixelFormat changes across pack switches.
    BOOL needPool = (pack.poolW != baseW || pack.poolH != baseH);
    if (!needPool && pack.colortexPingA.count == 16 && pack.colortexPingB.count == 16) {
        for (int i = 0; i < 16; ++i) {
            if ((pack.referencedColortexMask & (1u << (uint32_t)i)) == 0) continue;
            id objA = pack.colortexPingA[i];
            id objB = pack.colortexPingB[i];
            MTLPixelFormat wantFmt = pack->colortexFormats[i];
            if (objA == [NSNull null] || objB == [NSNull null] ||
                ((id<MTLTexture>)objA).pixelFormat != wantFmt ||
                ((id<MTLTexture>)objB).pixelFormat != wantFmt) {
                needPool = YES;
                break;
            }
        }
    }
    if (needPool && pack.colortexPingA.count == 16 && pack.colortexPingB.count == 16) {
        for (int i = 0; i < 16; ++i) {
            if ((pack.referencedColortexMask & (1u << (uint32_t)i)) == 0) {
                pack.colortexPingA[i] = [NSNull null];
                pack.colortexPingB[i] = [NSNull null];
                continue;
            }
            MTLPixelFormat wantFmt = pack->colortexFormats[i];
            BOOL wantMips = (((pack.mipmappedColortexMask | pack.colortexMipmapsMask) & (1u << (uint32_t)i)) != 0)
                && !isFloat32PixelFormat(wantFmt);
            id<MTLTexture> texA = makePackPrivateTexture(device, baseW, baseH, wantFmt,
                                                         [NSString stringWithFormat:@"MRTX_Colortex%d_A", i], wantMips);
            id<MTLTexture> texB = makePackPrivateTexture(device, baseW, baseH, wantFmt,
                                                         [NSString stringWithFormat:@"MRTX_Colortex%d_B", i], wantMips);
            if (!texA || !texB) return NO;
            pack.colortexPingA[i] = texA;
            pack.colortexPingB[i] = texB;
        }
        pack.poolW = baseW;
        pack.poolH = baseH;
        pack.persistentClearedMask = 0;
        pack.persistentPingFlipMask = 0;
    }

    if (!pack.fallbackLUT2D) pack.fallbackLUT2D = makeFallback2DLUT(device);
    if (!pack.fallbackLUT3D) pack.fallbackLUT3D = makeFallback3DLUT(device);
    return YES;
}

- (id<MTLTexture>)resolveLUTForCompiledPack:(MRTXCompiledPack *)pack
                                samplerName:(NSString *)samplerName
                                   prefer3D:(BOOL)prefer3D {
    if (!pack) return nil;
    if (samplerName.length && pack.lutTextures) {
        id<MTLTexture> hit = pack.lutTextures[samplerName];
        if (hit) return hit;
    }
    return prefer3D ? pack.fallbackLUT3D : pack.fallbackLUT2D;
}

@end
