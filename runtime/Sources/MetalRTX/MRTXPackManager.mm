// MRTXPackManager.mm — Universal Native Metal `.mclpack` Loader, Async Compiler,
// MTLBinaryArchive Caching & Reference MetalRTX_Cinema.mclpack Auto-Installer (v0.4).
//
// Strictly ARC-safe, zero non-trivial C++ global constructors, zero UI-thread stalls.

#import "MRTXPackManager.h"
#import "MetalRTXShaders.h"

#import <os/lock.h>
#include <cstdint>
#include <cstring>

@implementation MRTXPackOption
@end

@implementation MRTXPackInfo
@end

@implementation MRTXCompiledPass
@end

@implementation MRTXCompiledPack
@end

// ---------------------------------------------------------------------------
// Reference Native Pack: MetalRTX_Cinema.mclpack (auto-installed on launch)
// ---------------------------------------------------------------------------

static NSString *const kRefPackFolderName = @"MetalRTX_Cinema.mclpack";
static NSString *const kRefPackVersion    = @"1.0.0";

static const char *const kRefCinemaManifestJSON = R"JSON({
  "name": "MetalRTX Cinema",
  "author": "MetalRTX",
  "version": "1.0.0",
  "format_version": 1,
  "type": "native_metal",
  "profiles": {
    "Low": {
      "gtao_enabled": false,
      "water_fx_enabled": false,
      "bloom_strength": 0.18,
      "fog_density": 0.25,
      "gtao_strength": 0.0,
      "water_reflect": 0.0,
      "exposure": 1.05,
      "vibrance": 0.16
    },
    "Medium": {
      "gtao_enabled": true,
      "water_fx_enabled": false,
      "bloom_strength": 0.32,
      "fog_density": 0.35,
      "gtao_strength": 0.32,
      "water_reflect": 0.0,
      "exposure": 1.06,
      "vibrance": 0.22
    },
    "High": {
      "gtao_enabled": true,
      "water_fx_enabled": true,
      "bloom_strength": 0.40,
      "fog_density": 0.42,
      "gtao_strength": 0.45,
      "water_reflect": 0.55,
      "exposure": 1.08,
      "vibrance": 0.26
    },
    "Ultra": {
      "gtao_enabled": true,
      "water_fx_enabled": true,
      "bloom_strength": 0.55,
      "fog_density": 0.52,
      "gtao_strength": 0.62,
      "water_reflect": 0.78,
      "exposure": 1.10,
      "vibrance": 0.30
    }
  },
  "options": [
    {
      "id": "gtao_enabled",
      "label": "GTAO Contact Shadows",
      "category": "Lighting",
      "type": "bool",
      "default": true,
      "binding": "constant",
      "slot": 0
    },
    {
      "id": "water_fx_enabled",
      "label": "Water Fresnel & Ripples",
      "category": "Water",
      "type": "bool",
      "default": true,
      "binding": "constant",
      "slot": 1
    },
    {
      "id": "bloom_strength",
      "label": "Bloom Strength",
      "category": "Atmosphere",
      "type": "float",
      "default": 0.40,
      "min": 0.0,
      "max": 1.5,
      "step": 0.01,
      "binding": "uniform",
      "slot": 0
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
      "slot": 1
    },
    {
      "id": "gtao_strength",
      "label": "AO Strength",
      "category": "Lighting",
      "type": "float",
      "default": 0.45,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 2
    },
    {
      "id": "water_reflect",
      "label": "Water Reflections",
      "category": "Water",
      "type": "float",
      "default": 0.55,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 3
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
      "slot": 4
    },
    {
      "id": "vibrance",
      "label": "Vibrance",
      "category": "Color",
      "type": "float",
      "default": 0.26,
      "min": 0.0,
      "max": 1.0,
      "step": 0.01,
      "binding": "uniform",
      "slot": 5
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
      "name": "cinema_composite",
      "shader_file": "shaders.metal",
      "fragment_function": "cinema_composite_fs",
      "scale": 1.0,
      "inputs": ["colortex0", "colortex1", "depthtex0", "depthtex1", "bloom_blurred"],
      "output": "final",
      "pixel_format": "bgra8",
      "is_final": true
    }
  ]
})JSON";

static const char *const kRefCinemaShadersMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

constant bool kGTAOEnabled [[function_constant(0)]];
constant bool kWaterFXEnabled [[function_constant(1)]];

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

static inline float luma(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

static inline float normDepth(float rawD, float isRev) {
    return (isRev > 0.5) ? (1.0 - rawD) : rawD;
}

static inline float linearDepth(float nd, float nearP, float farP) {
    return (nearP * farP) / max(farP - nd * (farP - nearP), 1e-4);
}

static inline float3 softFilmic(float3 x) {
    x = max(x, 0.0);
    const float knee = 0.70;
    const float head = 1.0 - knee;
    float3 ex = max(x - knee, 0.0);
    float3 rolled = knee + head * (ex / (ex + head));
    float3 m = select(rolled, x, x <= knee);
    float peak = max(m.r, max(m.g, m.b));
    float desat = smoothstep(0.68, 1.05, peak) * 0.16;
    return clamp(mix(m, float3(luma(m)), desat), 0.0, 1.0);
}

static inline float3 vibranceLinear(float3 c, float amount) {
    float l = max(luma(c), 1e-5);
    float mx = max(c.r, max(c.g, c.b));
    float mn = min(c.r, min(c.g, c.b));
    float sat = clamp((mx - mn) / max(mx, 1e-4), 0.0, 1.0);
    float guard = smoothstep(0.02, 0.18, l);
    return max(mix(float3(l), c, 1.0 + amount * (1.0 - sat * sat) * guard), 0.0);
}

fragment float4 cinema_bloom_extract_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortex0 [[texture(0)]],
    depth2d<float> depthtex0 [[texture(1)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float2 o = u.invResolution * 0.75;
    float3 c = (
        srgbToLinear(colortex0.sample(linSamp, in.uv + float2(-o.x, -o.y)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, in.uv + float2( o.x, -o.y)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, in.uv + float2(-o.x,  o.y)).rgb) +
        srgbToLinear(colortex0.sample(linSamp, in.uv + float2( o.x,  o.y)).rgb)
    ) * 0.25;

    float d = normDepth(depthtex0.sample(nearSamp, in.uv), u.isReversedZ);
    bool isSky = (d >= 0.999995);
    float thr = isSky ? 0.82 : 0.64;
    float knee = 0.24;
    float br = max(c.r, max(c.g, c.b));
    float soft = clamp(br - thr + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / (4.0 * knee);
    float contrib = max(soft, br - thr) / max(br, 1e-5);
    float3 bright = c * contrib * (isSky ? 0.6 : 1.0);
    return float4(min(bright, float3(3.0)), 1.0);
}

fragment float4 cinema_bloom_blur_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> bloomHalf [[texture(0)]],
    sampler linSamp [[sampler(0)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float2 t = u.invResolution * 2.5;
    float3 sum = bloomHalf.sample(linSamp, in.uv).rgb * 4.0;
    sum += bloomHalf.sample(linSamp, in.uv + float2(-t.x, -t.y)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, in.uv + float2( t.x, -t.y)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, in.uv + float2(-t.x,  t.y)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, in.uv + float2( t.x,  t.y)).rgb * 2.0;
    sum += bloomHalf.sample(linSamp, in.uv + float2(-t.x * 2.0, 0.0)).rgb;
    sum += bloomHalf.sample(linSamp, in.uv + float2( t.x * 2.0, 0.0)).rgb;
    sum += bloomHalf.sample(linSamp, in.uv + float2( 0.0, -t.y * 2.0)).rgb;
    sum += bloomHalf.sample(linSamp, in.uv + float2( 0.0,  t.y * 2.0)).rgb;
    return float4(sum * (1.0 / 16.0), 1.0);
}

static inline float computeGTAO(
    float2 uv,
    float viewZ,
    float3 normal,
    depth2d<float> depthtex0,
    sampler nearSamp,
    constant MRTXFrameUniforms &u
) {
    const float2 dirs[8] = {
        float2( 1.0,  0.0), float2(-1.0,  0.0),
        float2( 0.0,  1.0), float2( 0.0, -1.0),
        float2( 0.707,  0.707), float2(-0.707,  0.707),
        float2( 0.707, -0.707), float2(-0.707, -0.707)
    };
    float radiusPx = clamp(24.0 / max(viewZ * 0.25, 0.5), 2.5, 16.0);
    float occ = 0.0;
    for (int i = 0; i < 8; ++i) {
        float2 suv = clamp(uv + dirs[i] * radiusPx * u.invResolution, 0.0, 1.0);
        float sd = normDepth(depthtex0.sample(nearSamp, suv), u.isReversedZ);
        float sz = linearDepth(sd, u.nearPlane, u.farPlane);
        float dz = viewZ - sz;
        // Contact shadow band: nearby occluders gently darken creases without halos.
        float rangeCheck = smoothstep(2.8, 0.25, abs(dz));
        float hit = smoothstep(0.03, 0.35, dz) * rangeCheck;
        occ += hit;
    }
    occ = occ * (1.0 / 8.0);
    // Modulate slightly by upward/crevice normal orientation for subtle grounding.
    float normalFactor = mix(1.0, 0.75, clamp(abs(normal.z), 0.0, 1.0));
    return clamp(1.0 - occ * normalFactor, 0.25, 1.0);
}

fragment float4 cinema_composite_fs(
    FullscreenOut in [[stage_in]],
    texture2d<float> colortex0 [[texture(0)]],
    texture2d<float> colortex1 [[texture(1)]],
    depth2d<float> depthtex0 [[texture(2)]],
    texture2d<float> depthtex1 [[texture(3)]],
    texture2d<float> bloomTex [[texture(4)]],
    sampler linSamp [[sampler(0)]],
    sampler nearSamp [[sampler(1)]],
    constant MRTXFrameUniforms &u [[buffer(0)]]
) {
    float bloomStrength = u.customParams[0];
    float fogDensity    = u.customParams[1];
    float gtaoStrength  = u.customParams[2];
    float waterReflect  = u.customParams[3];
    float exposure      = u.customParams[4];
    float vibrance      = u.customParams[5];

    float rawD0 = depthtex0.sample(nearSamp, in.uv);
    float rawD1 = depthtex1.sample(nearSamp, in.uv).r;
    float nd0 = normDepth(rawD0, u.isReversedZ);
    float nd1 = normDepth(rawD1, u.isReversedZ);
    bool isSky = (nd0 >= 0.999995);

    float4 nw = colortex1.sample(linSamp, in.uv);
    float3 normal = normalize(nw.xyz + float3(0.0, 0.0, 1e-4));
    float waterMask = nw.w;

    float3 src = srgbToLinear(colortex0.sample(linSamp, in.uv).rgb);
    float viewZ = linearDepth(nd0, u.nearPlane, u.farPlane);

    // 1. Depth-normal GTAO contact shadows (compile-time specialized via function_constant(0)).
    if (kGTAOEnabled && !isSky && gtaoStrength > 0.01 && waterMask < 0.5) {
        float ao = computeGTAO(in.uv, viewZ, normal, depthtex0, nearSamp, u);
        float aoMix = mix(1.0, ao, clamp(gtaoStrength, 0.0, 1.0) * smoothstep(90.0, 18.0, viewZ));
        src *= aoMix;
    }

    // 2. Animated water Fresnel reflections & subtle depth-aware ripples (function_constant(1)).
    if (kWaterFXEnabled && !isSky && waterMask > 0.5 && waterReflect > 0.01) {
        float opaqueZ = linearDepth(nd1, u.nearPlane, u.farPlane);
        float waterThickness = clamp((opaqueZ - viewZ) * 0.25, 0.0, 1.0);
        float t = u.frameTimeCounter;
        float2 p = in.uv * float2(26.0, 18.0);
        float waveA = sin(p.x * 1.7 + p.y * 0.9 + t * 2.1);
        float waveB = cos(p.x * 0.8 - p.y * 2.1 - t * 1.6);
        float2 ripple = float2(waveA, waveB) * (0.0022 + 0.0028 * waterThickness);

        float3 viewDir = normalize(float3(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0, -1.6));
        float3 rippleN = normalize(normal + float3(ripple.x * 26.0, ripple.y * 26.0, 0.0));
        float ndotv = clamp(abs(dot(rippleN, viewDir)), 0.0, 1.0);
        float fresnel = 0.06 + 0.94 * pow(1.0 - ndotv, 4.0);

        float2 reflUV = clamp(float2(in.uv.x, 1.0 - in.uv.y) + ripple, 0.0, 1.0);
        float3 reflCol = srgbToLinear(colortex0.sample(linSamp, reflUV).rgb);
        float3 skyProbe = mix(u.skyColor.rgb, reflCol, 0.55);
        float mixAmt = clamp(fresnel * waterReflect * (0.35 + 0.65 * waterThickness), 0.0, 0.68);
        src = mix(src, skyProbe, mixAmt);
        // Subtle turquoise depth absorption tint.
        src = mix(src, src * float3(0.76, 0.94, 1.04), waterThickness * 0.22);
    }

    // 3. Atmospheric distance fog.
    if (fogDensity > 0.001) {
        float3 fogCol = u.fogColor.rgb;
        if (!isSky) {
            float dNorm = max(viewZ - 14.0, 0.0);
            float fogAmt = 1.0 - exp(-pow(dNorm * 0.0070, 1.25) * fogDensity);
            src = mix(src, fogCol, clamp(fogAmt, 0.0, 0.72));
        } else {
            float band = exp(-pow(abs(in.uv.y - 0.52) * 5.2, 2.0));
            src += fogCol * (band * 0.035 * fogDensity);
        }
    }

    // 4. Soft half-res bloom.
    if (bloomStrength > 0.001) {
        float3 bloom = bloomTex.sample(linSamp, in.uv).rgb;
        src += bloom * (bloomStrength * 0.48);
    }

    // 5. Exposure + shadow-preserving filmic tonemap + linear vibrance + single sRGB encode.
    float3 mapped = softFilmic(src * exposure);
    if (vibrance > 0.001) {
        mapped = clamp(vibranceLinear(mapped, vibrance), 0.0, 1.0);
    }

    float2 centered = in.uv * 2.0 - 1.0;
    float vig = 1.0 - smoothstep(0.68, 2.15, dot(centered, centered)) * 0.09;
    mapped *= vig;

    return float4(linearToSrgb(mapped), 1.0);
}
)MSL";

// ---------------------------------------------------------------------------
// Helpers (pure C / Obj-C — zero dynamic C++ global constructors)
// ---------------------------------------------------------------------------

static uint64_t fnv1aBytes(const void *data, size_t len, uint64_t seed = 14695981039346656037ULL) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = seed;
    for (size_t i = 0; i < len; ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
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

static void appendDebugLogLine(NSString *line) {
    NSString *path = debugLogPath();
    if (!path || !line.length) return;
    NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line];
    [[existing stringByAppendingString:entry] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSURL *packArchiveURL(uint64_t hashKey) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    if (!caches.firstObject) return nil;
    NSString *name = [NSString stringWithFormat:@"metalrtx_pack_%016llx.metallib", (unsigned long long)hashKey];
    return [NSURL fileURLWithPath:[caches.firstObject stringByAppendingPathComponent:name]];
}

static void writePackErrorLog(NSString *msg) {
    NSLog(@"[MetalRTXPack] ERROR: %@", msg);
    NSString *path = errorLogPath();
    if (!path) return;
    NSString *payload = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], msg ?: @"Unknown pack error"];
    [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSString *const kKeyActivePackId = @"com.metalrtx.activePackId";

static NSString *profileKeyForPack(NSString *packId) {
    return [NSString stringWithFormat:@"com.metalrtx.pack.%@.profile", packId];
}

static NSString *optionsKeyForPack(NSString *packId) {
    return [NSString stringWithFormat:@"com.metalrtx.pack.%@.options", packId];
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
    if (!fmtStr) return MTLPixelFormatRGBA16Float;
    NSString *low = fmtStr.lowercaseString;
    if ([low isEqualToString:@"bgra8"] || [low isEqualToString:@"bgra8unorm"]) {
        return MTLPixelFormatBGRA8Unorm;
    }
    return MTLPixelFormatRGBA16Float;
}

static id<MTLTexture> makePackPrivateTexture(id<MTLDevice> device,
                                             NSUInteger w,
                                             NSUInteger h,
                                             MTLPixelFormat fmt,
                                             NSString *label) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                  width:(w > 0 ? w : 1)
                                                                                 height:(h > 0 ? h : 1)
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    tex.label = label;
    return tex;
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
            if (![ver isKindOfClass:[NSString class]] || ![ver isEqualToString:kRefPackVersion]) {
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
        NSLog(@"[MetalRTXPack] Installed reference pack %@", kRefPackFolderName);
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

    // Profiles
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

    // Options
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
    NSLog(@"[MetalRTXPack] Discovered %lu .mclpack pack(s): %@", (unsigned long)found.count, idSummary);
    appendDebugLogLine([NSString stringWithFormat:@"pack_scan count=%lu packs=[%@]",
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

    NSString *savedPackId = [[NSUserDefaults standardUserDefaults] stringForKey:kKeyActivePackId] ?: @"";
    os_unfair_lock_lock(&_lock);
    MRTXPackInfo *info = [self findPackInfoLocked:savedPackId];
    if (info) {
        self.selectedPackId = info.packId;
        [self loadPersistedStateForPackLocked:info];
    } else {
        self.selectedPackId = @"";
        [self loadPersistedStateForPackLocked:nil];
    }
    os_unfair_lock_unlock(&_lock);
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
    os_unfair_lock_lock(&_lock);
    if (!self.cachedDevice) {
        self.cachedDevice = device;
        if (self.selectedPackId.length > 0) {
            info = [self findPackInfoLocked:self.selectedPackId];
            vals = [self.optionValues copy];
            shouldKickCompile = (info != nil);
        }
    }
    os_unfair_lock_unlock(&_lock);
    if (shouldKickCompile && info) {
        [self compilePackAsync:info optionValues:vals device:device];
    }
}

- (void)selectPackWithId:(NSString *)packId device:(id<MTLDevice>)device {
    NSString *target = packId ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:target forKey:kKeyActivePackId];

    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
    id<MTLDevice> dev = device;
    os_unfair_lock_lock(&_lock);
    if (!dev) dev = self.cachedDevice;
    else self.cachedDevice = dev;

    if (!target.length) {
        _compileGen++;
        self.selectedPackId = @"";
        [self loadPersistedStateForPackLocked:nil];
        self.compiledPack = nil;
        os_unfair_lock_unlock(&_lock);
        [self emitStatus:@"" compiling:NO hasError:NO];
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
    os_unfair_lock_unlock(&_lock);

    if (dev) {
        [self compilePackAsync:info optionValues:vals device:dev];
    } else {
        [self emitStatus:@"Waiting for GPU..." compiling:YES hasError:NO];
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

    if (constantsChanged && dev) {
        [self compilePackAsync:info optionValues:vals device:dev];
    }
}

- (void)setOptionId:(NSString *)optionId value:(id)value device:(id<MTLDevice>)device {
    if (!optionId.length) return;
    MRTXPackInfo *info = nil;
    NSDictionary *vals = nil;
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
    vals = [self.optionValues copy];
    NSString *packId = [info.packId copy];
    os_unfair_lock_unlock(&_lock);

    [[NSUserDefaults standardUserDefaults] setObject:vals forKey:optionsKeyForPack(packId)];

    if (isConstant && dev) {
        [self compilePackAsync:info optionValues:vals device:dev];
    }
}

- (void)compilePackAsync:(MRTXPackInfo *)info
            optionValues:(NSDictionary<NSString *, id> *)optionValues
                  device:(id<MTLDevice>)device {
    if (!info || !device) return;

    uint64_t myGen = 0;
    os_unfair_lock_lock(&_lock);
    myGen = ++_compileGen;
    os_unfair_lock_unlock(&_lock);

    [self emitStatus:@"Compiling..." compiling:YES hasError:NO];

    NSString *packDir = info.dirPath;
    NSString *manifestPath = [packDir stringByAppendingPathComponent:@"manifest.json"];

    dispatch_async(_compileQueue, ^{
        @autoreleasepool {
            @try {
                NSData *manifestData = [NSData dataWithContentsOfFile:manifestPath];
                NSDictionary *manifest = manifestData
                    ? [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:nil]
                    : nil;
                NSArray *rawPasses = [manifest isKindOfClass:[NSDictionary class]] && [manifest[@"passes"] isKindOfClass:[NSArray class]]
                    ? manifest[@"passes"] : nil;
                if (!rawPasses.count) {
                    writePackErrorLog([NSString stringWithFormat:@"Pack '%@' has no passes in manifest.json", info.name]);
                    [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                    return;
                }

                // Build MTLFunctionConstantValues from active "constant" options & compute cache hash.
                MTLFunctionConstantValues *fcv = [[MTLFunctionConstantValues alloc] init];
                uint64_t hashKey = fnv1aBytes(info.packId.UTF8String, info.packId.length);
                for (MRTXPackOption *opt in info.options) {
                    if (![opt.binding isEqualToString:@"constant"] || opt.slot < 0) continue;
                    id val = optionValues[opt.optionId] ?: opt.defaultVal;
                    NSUInteger idx = (NSUInteger)opt.slot;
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

                // Compile/cache each shader_file referenced by passes.
                NSMutableDictionary<NSString *, id<MTLLibrary>> *libraries = [NSMutableDictionary dictionary];
                MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
                opts.fastMathEnabled = YES;

                for (id pObj in rawPasses) {
                    if (![pObj isKindOfClass:[NSDictionary class]]) continue;
                    NSString *shaderFile = pObj[@"shader_file"];
                    if (![shaderFile isKindOfClass:[NSString class]] || !shaderFile.length) continue;
                    if (libraries[shaderFile]) continue;
                    NSString *fullShaderPath = [packDir stringByAppendingPathComponent:shaderFile];
                    NSString *src = [NSString stringWithContentsOfFile:fullShaderPath encoding:NSUTF8StringEncoding error:nil];
                    if (!src.length) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@': missing shader file '%@'", info.name, shaderFile]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }
                    NSData *srcData = [src dataUsingEncoding:NSUTF8StringEncoding];
                    hashKey = fnv1aBytes(srcData.bytes, srcData.length, hashKey);

                    NSError *libErr = nil;
                    id<MTLLibrary> lib = [device newLibraryWithSource:src options:opts error:&libErr];
                    if (!lib) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@' (%@) MSL compile error:\n%@",
                                           info.name, shaderFile, libErr.localizedDescription ?: @"unknown"]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }
                    libraries[shaderFile] = lib;
                }

                // Load or create per-pack MTLBinaryArchive cache.
                id<MTLBinaryArchive> archive = nil;
                NSURL *archURL = packArchiveURL(hashKey);
                if (@available(iOS 14.0, *)) {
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
                }

                // Fallback built-in vertex library if a third-party pack omits mrtx_fullscreen_vs.
                id<MTLLibrary> fallbackVSLib = nil;
                BOOL addedToArchive = NO;
                NSMutableArray<MRTXCompiledPass *> *compiledPasses = [NSMutableArray arrayWithCapacity:rawPasses.count];

                for (id pObj in rawPasses) {
                    if (![pObj isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *pdDict = (NSDictionary *)pObj;
                    NSString *passName = [pdDict[@"name"] isKindOfClass:[NSString class]] ? pdDict[@"name"] : @"pass";
                    NSString *shaderFile = [pdDict[@"shader_file"] isKindOfClass:[NSString class]] ? pdDict[@"shader_file"] : @"shaders.metal";
                    NSString *fragName = [pdDict[@"fragment_function"] isKindOfClass:[NSString class]] ? pdDict[@"fragment_function"] : nil;
                    if (!fragName.length) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@' pass '%@' missing fragment_function", info.name, passName]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }

                    id<MTLLibrary> lib = libraries[shaderFile];
                    if (!lib) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@' pass '%@' missing library %@", info.name, passName, shaderFile]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }

                    id<MTLFunction> vs = [lib newFunctionWithName:@"mrtx_fullscreen_vs"];
                    if (!vs) {
                        if (!fallbackVSLib) {
                            NSString *builtinSrc = [NSString stringWithUTF8String:metalrtx::kPostProcessMSL];
                            fallbackVSLib = [device newLibraryWithSource:builtinSrc options:opts error:nil];
                        }
                        vs = [fallbackVSLib newFunctionWithName:@"mrtx_fullscreen_vs"];
                    }

                    NSError *fnErr = nil;
                    id<MTLFunction> fs = [lib newFunctionWithName:fragName constantValues:fcv error:&fnErr];
                    if (!fs) {
                        // Retry without constantValues for packs whose fragment shader declares none.
                        fs = [lib newFunctionWithName:fragName];
                    }
                    if (!vs || !fs) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@' pass '%@' function '%@' failed: %@",
                                           info.name, passName, fragName, fnErr.localizedDescription ?: @"not found"]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }

                    BOOL isFinal = [pdDict[@"is_final"] boolValue];
                    MTLPixelFormat outFmt = parsePixelFormat(pdDict[@"pixel_format"]);

                    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
                    rpd.label = [NSString stringWithFormat:@"MRTX_Pack_%@_%@", info.packId, passName];
                    rpd.vertexFunction = vs;
                    rpd.fragmentFunction = fs;
                    rpd.colorAttachments[0].pixelFormat = outFmt;
                    rpd.colorAttachments[0].blendingEnabled = NO;
                    if (archive) rpd.binaryArchives = @[archive];

                    NSError *psoErr = nil;
                    id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:rpd error:&psoErr];
                    if (!pso) {
                        writePackErrorLog([NSString stringWithFormat:@"Pack '%@' pass '%@' PSO error: %@",
                                           info.name, passName, psoErr.localizedDescription ?: @"unknown"]);
                        [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
                        return;
                    }

                    if (archive) {
                        @try {
                            if ([archive addRenderPipelineFunctionsWithDescriptor:rpd error:nil]) {
                                addedToArchive = YES;
                            }
                        } @catch (NSException *ex) {
                            NSLog(@"[MetalRTXPack] BinaryArchive add exception: %@", ex);
                        }
                    }

                    MRTXCompiledPass *cp = [[MRTXCompiledPass alloc] init];
                    cp.name = passName;
                    cp.fragmentFunction = fragName;
                    float sc = [pdDict[@"scale"] respondsToSelector:@selector(floatValue)] ? [pdDict[@"scale"] floatValue] : 1.0f;
                    if (sc <= 0.1f) sc = 1.0f;
                    cp.scale = sc;
                    cp.inputNames = [pdDict[@"inputs"] isKindOfClass:[NSArray class]] ? pdDict[@"inputs"] : @[];
                    cp.outputName = [pdDict[@"output"] isKindOfClass:[NSString class]] ? pdDict[@"output"] : passName;
                    cp.outputPixelFormat = outFmt;
                    cp.isFinal = isFinal;
                    cp.pipelineState = pso;
                    [compiledPasses addObject:cp];
                }

                if (addedToArchive && archive && archURL) {
                    @try {
                        [archive serializeToURL:archURL error:nil];
                    } @catch (NSException *ex) {
                        NSLog(@"[MetalRTXPack] BinaryArchive serialize exception: %@", ex);
                    }
                }

                MRTXCompiledPack *compiled = [[MRTXCompiledPack alloc] init];
                compiled.info = info;
                compiled.passes = compiledPasses;
                compiled.ready = (compiledPasses.count > 0);

                // Atomic swap only if no newer compile superseded this one.
                BOOL swapped = NO;
                os_unfair_lock_lock(&self->_lock);
                if (myGen == self->_compileGen && [self.selectedPackId isEqualToString:info.packId]) {
                    self.compiledPack = compiled;
                    swapped = YES;
                }
                os_unfair_lock_unlock(&self->_lock);

                if (swapped) {
                    NSLog(@"[MetalRTXPack] Activated '%@' (%lu passes)", info.name, (unsigned long)compiledPasses.count);
                    [self emitStatus:[NSString stringWithFormat:@"Active: %@", info.name] compiling:NO hasError:NO];
                }
            } @catch (NSException *ex) {
                writePackErrorLog([NSString stringWithFormat:@"Pack compile exception: %@", ex]);
                [self emitStatus:@"Error: see metalrtx_error.txt" compiling:NO hasError:YES];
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
    if (pack.baseW == baseW && pack.baseH == baseH) {
        BOOL allPresent = YES;
        for (MRTXCompiledPass *cp in pack.passes) {
            if (!cp.renderTargetTex) { allPresent = NO; break; }
        }
        if (allPresent) return YES;
    }

    for (MRTXCompiledPass *cp in pack.passes) {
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
    return YES;
}

@end
