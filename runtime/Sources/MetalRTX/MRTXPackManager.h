#ifndef MRTX_PACK_MANAGER_H
#define MRTX_PACK_MANAGER_H

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Thread-safe append to <AppSandbox>/Documents/metalrtx_debug.txt.
void MRTXPackManagerLogDebug(NSString *line);

/// Truncates <AppSandbox>/Documents/metalrtx_session_log.txt fresh on launch and writes banner.
void MRTXSessionLogReset(NSString *banner);

/// Thread-safe continuous append to <AppSandbox>/Documents/metalrtx_session_log.txt.
void MRTXSessionLogAppend(NSString *text);

/// Truncates <AppSandbox>/Documents/MetalRTX/metalrtx_full_report.txt fresh on launch and writes banner.
void MRTXFullReportReset(NSString *banner);

/// Thread-safe append to <AppSandbox>/Documents/MetalRTX/metalrtx_full_report.txt (capped at ~2 MB).
void MRTXFullReportAppend(NSString *text);

/// Thread-safe prominent inline [ERROR] banner in <AppSandbox>/Documents/MetalRTX/metalrtx_full_report.txt.
void MRTXFullReportError(NSString *source, NSString *message);

#ifdef __cplusplus
}
#endif

// Universal Native Metal `.mclpack` Loader, 16-Slot MRT Ping-Pong Pool, LUT Loader & Async Compiler (v0.8.0).
// ARC-safety rule: NO @property names starting with copy/new/alloc/mutableCopy + [A-Z].

@interface MRTXGBufferContract : NSObject
@property (nonatomic, assign) NSInteger sceneColorSlot;      // 0..15 (e.g. 1 for MakeUp-UltraFast)
@property (nonatomic, assign) NSInteger normalSlot;          // 0..15
@property (nonatomic, strong) NSString *normalEncoding;      // "view_01" | "world_01" | "octahedral"
@property (nonatomic, assign) NSInteger lightmapSlot;        // 0..15
@property (nonatomic, strong) NSString *lightmapChannels;    // "rg" | "gb" | "ba" | "a"
@property (nonatomic, assign) NSInteger materialSlot;        // -1 or 0..15
@property (nonatomic, assign) float recommendedExposure;
@property (nonatomic, assign) BOOL preferSoftTonemap;
@end

@interface MRTXLUTInfo : NSObject
@property (nonatomic, strong) NSString *samplerName;
@property (nonatomic, strong) NSString *stage;
@property (nonatomic, strong) NSString *path;
@property (nonatomic, strong) NSString *dimension;      // "2d" | "3d"
@property (nonatomic, strong) NSString *internalFormat; // e.g. "R8", "RGB16F", "RGBA8"
@property (nonatomic, assign) NSUInteger width;
@property (nonatomic, assign) NSUInteger height;
@property (nonatomic, assign) NSUInteger depth;
@property (nonatomic, strong) NSString *pixelFormat;
@property (nonatomic, strong) NSString *dataType;
@end

@interface MRTXPackOption : NSObject
@property (nonatomic, strong) NSString *optionId;
@property (nonatomic, strong) NSString *label;
@property (nonatomic, strong) NSString *category;
@property (nonatomic, strong) NSString *type;     // "bool" | "float" | "int" | "enum"
@property (nonatomic, strong) NSString *binding;  // "uniform" | "constant"
@property (nonatomic, assign) NSInteger slot;     // uniform index (0..31) or function constant index
@property (nonatomic, assign) BOOL hidden;        // profile-driven / internal option hidden from slider list
@property (nonatomic, strong) id defaultVal;
@property (nonatomic, assign) double minVal;
@property (nonatomic, assign) double maxVal;
@property (nonatomic, assign) double stepVal;
@property (nonatomic, strong) NSArray<NSString *> *enumValues;
@end

@interface MRTXPackInfo : NSObject
@property (nonatomic, strong) NSString *packId;       // folder name without .mclpack (or "" for built-in)
@property (nonatomic, strong) NSString *dirPath;
@property (nonatomic, strong) NSString *name;
@property (nonatomic, strong) NSString *author;
@property (nonatomic, strong) NSString *version;
@property (nonatomic, assign) NSInteger formatVersion;
@property (nonatomic, strong) NSString *packType;     // "java_converted" | "native_metal" | "builtin"
@property (nonatomic, strong) NSString *runtimeTarget; // "v0.5" | "v0.4"
@property (nonatomic, strong) NSString *deviceTargetId;
@property (nonatomic, assign) NSInteger deviceMaxActivePasses;
@property (nonatomic, assign) float deviceBufferScale;
@property (nonatomic, strong) NSArray<MRTXLUTInfo *> *luts;
@property (nonatomic, strong) MRTXGBufferContract *gbufferContract;
@property (nonatomic, strong) NSArray<NSString *> *profileOrder;
@property (nonatomic, strong) NSDictionary<NSString *, NSDictionary<NSString *, id> *> *profiles;
@property (nonatomic, strong) NSArray<MRTXPackOption *> *options;
@end

@interface MRTXCompiledPass : NSObject
@property (nonatomic, strong) NSString *name;
@property (nonatomic, strong) NSString *stage;              // "shadow" | "gbuffers" | "deferred" | "composite" | "final"
@property (nonatomic, strong) NSString *sourceProgram;      // resolved fallback source program name
@property (nonatomic, strong) NSString *vertexFunctionName; // "mrtx_fullscreen_vs" or "mrtx_<pass>_vs"
@property (nonatomic, strong) NSString *vertexLayout;       // "fullscreen" | "renderchunk" | "actor" | "sky"
@property (nonatomic, strong) NSArray<NSString *> *vertexInputSlots; // manifest vertex_inputs (e.g. ["noisetex"])
@property (nonatomic, strong) NSString *fragmentFunction;
@property (nonatomic, assign) float scale;
@property (nonatomic, assign) BOOL transientOutput;
@property (nonatomic, strong) NSArray<NSString *> *inputNames;
@property (nonatomic, strong) NSString *outputName;
@property (nonatomic, strong) NSArray<NSString *> *outputTargets;
@property (nonatomic, assign) BOOL fusedPresent;
@property (nonatomic, strong) NSArray<NSNumber *> *mrtColorSlots;
@property (nonatomic, assign) BOOL isMRT;
@property (nonatomic, assign) BOOL isVoidFragment;          // true for depth-only geometry passes (0 color attachments)
@property (nonatomic, assign) MTLPixelFormat outputPixelFormat;
@property (nonatomic, assign) BOOL isFinal;
@property (nonatomic, assign) BOOL blendEnabled;
@property (nonatomic, assign) MTLBlendFactor blendSrcRGB;
@property (nonatomic, assign) MTLBlendFactor blendDstRGB;
@property (nonatomic, assign) MTLBlendFactor blendSrcAlpha;
@property (nonatomic, assign) MTLBlendFactor blendDstAlpha;
@property (nonatomic, assign) BOOL hasAlphaTest;
@property (nonatomic, assign) float alphaTestRef;
@property (nonatomic, assign) BOOL depthWriteEnabled;
@property (nonatomic, assign) MTLCullMode cullMode;
@property (nonatomic, assign) uint32_t flipBuffersMask;     // bits 0..15 for colortex0..colortex15
@property (nonatomic, assign) uint32_t noFlipMask;
@property (nonatomic, assign) uint32_t readMask;
@property (nonatomic, assign) uint32_t writeMask;
@property (nonatomic, assign) uint32_t blendedMask;
@property (nonatomic, assign) BOOL readsDepth0;
@property (nonatomic, assign) BOOL trianglePull;
@property (nonatomic, assign) BOOL actorStream;
@property (nonatomic, assign) BOOL materialView;
@property (nonatomic, assign) BOOL baseLevelOnly;
@property (nonatomic, assign) BOOL usesPool;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipelineState;
@property (nonatomic, strong) id<MTLTexture> renderTargetTex;
@end

@interface MRTXCompiledPack : NSObject {
@public
    MTLPixelFormat colortexFormats[16];
    MTLClearColor colortexClearColors[16];
}
@property (nonatomic, strong) MRTXPackInfo *info;
@property (nonatomic, assign) NSInteger formatVersion;
@property (nonatomic, assign) BOOL isUniversalPack;
@property (nonatomic, assign) uint16_t explicitClearColorMask;
@property (nonatomic, assign) BOOL hasCompiledGBuffers;
@property (nonatomic, strong) NSArray<MRTXCompiledPass *> *passes;          // fullscreen passes only (deferred*/composite*/final)
@property (nonatomic, strong) NSArray<MRTXCompiledPass *> *geometryPasses;  // compiled shadow + gbuffers_* passes
@property (nonatomic, strong) MRTXCompiledPass *gbuffersTerrainPass;
@property (nonatomic, strong) MRTXCompiledPass *gbuffersTerrainCutoutPass;
@property (nonatomic, strong) MRTXCompiledPass *gbuffersWaterPass;
@property (nonatomic, strong) MRTXCompiledPass *gbuffersEntitiesPass;
@property (nonatomic, strong) MRTXCompiledPass *gbuffersSkyBasicPass;
@property (nonatomic, strong) MRTXCompiledPass *shadowPass;
@property (nonatomic, assign) uint32_t referencedColortexMask; // bits 0..15 for colortex0..colortex15
@property (nonatomic, assign) uint32_t seedColorMask;          // bits 0..15 read before any active pass writes them
@property (nonatomic, assign) uint32_t mipmappedColortexMask;  // bits 0..15 sampled with explicit mip level()
@property (nonatomic, assign) uint32_t colortexMipmapsMask;    // bits 0..15 declared mipmap=true in manifest.json
@property (nonatomic, assign) uint32_t colortexClearMask;      // bits 0..15 cleared each frame (1=clear, 0=keep)
@property (nonatomic, assign) uint32_t persistentColortexMask; // bits 0..15 marked clear=false (temporal/history buffers)
@property (nonatomic, assign) uint32_t persistentClearedMask;  // bits 0..15 already initialized once
@property (nonatomic, assign) uint16_t persistentPingFlipMask; // persisted ping-pong read side per slot 0..15
@property (nonatomic, assign) NSUInteger shadowResolution;
@property (nonatomic, assign) BOOL shadowsDisabled;
@property (nonatomic, assign) BOOL skipCutoutCasters;
@property (nonatomic, assign) float shadowDistance;
@property (nonatomic, assign) float sunPathRotation;
@property (nonatomic, assign) BOOL shadowHardwareFiltering0;
@property (nonatomic, assign) BOOL shadowHardwareFiltering1;
@property (nonatomic, assign) BOOL usesOpaqueDepth;
@property (nonatomic, assign) BOOL usesShadowDepth;
@property (nonatomic, assign) BOOL usesShadowColor;
@property (nonatomic, strong) id<MTLTexture> neutralShadowDepth;
@property (nonatomic, strong) id<MTLTexture> neutralShadowColor;
@property (nonatomic, assign) BOOL cameraRelativeShadow;
@property (nonatomic, assign) int32_t solidMaterial;
@property (nonatomic, assign) int32_t cutoutMaterial;
@property (nonatomic, assign) int32_t translucentMaterial;
@property (nonatomic, assign) BOOL casterMapsReady;
@property (nonatomic, strong) id<MTLTexture> casterDepth;
@property (nonatomic, strong) id<MTLTexture> casterDepthOpaque;
@property (nonatomic, strong) id<MTLTexture> casterColor0;
@property (nonatomic, strong) id<MTLTexture> casterColor1;
@property (nonatomic, assign) int lastDimensionId;             // resets persistent history when dimension changes
@property (nonatomic, assign) uint64_t compileToken;           // monotonic id triggering 1-frame GPU probe
@property (nonatomic, assign) BOOL needsSynthGBuffer;
@property (nonatomic, assign) BOOL fastMathUsed;
@property (nonatomic, assign) NSUInteger mrtPassCount;
@property (nonatomic, assign) NSUInteger skippedPassCount;
@property (nonatomic, assign) NSUInteger lutCount;
@property (nonatomic, assign) BOOL hasFinalPass;
@property (nonatomic, strong) NSMutableArray *colortexPingA;   // 16 entries (id<MTLTexture> or NSNull)
@property (nonatomic, strong) NSMutableArray *colortexPingB;   // 16 entries (id<MTLTexture> or NSNull)
@property (nonatomic, assign) NSUInteger poolW;
@property (nonatomic, assign) NSUInteger poolH;
@property (nonatomic, strong) NSDictionary<NSString *, id<MTLTexture>> *lutTextures;
@property (nonatomic, strong) id<MTLTexture> fallbackLUT2D;
@property (nonatomic, strong) id<MTLTexture> fallbackLUT3D;
@property (nonatomic, assign) NSUInteger baseW;
@property (nonatomic, assign) NSUInteger baseH;
@property (nonatomic, assign) BOOL ready;
- (MTLPixelFormat)colortexFormatAtSlot:(NSInteger)slot;
- (MTLClearColor)colortexClearColorAtSlot:(NSInteger)slot;
@end

typedef void (^MRTXPackStatusBlock)(NSString *status, BOOL isCompiling, BOOL hasError);

@interface MRTXPackManager : NSObject

+ (instancetype)shared;

/// Auto-creates Documents/MetalRTX/packs/, installs/upgrades MetalRTX_Cinema.mclpack (v2.0.0),
/// scans all .mclpack folders, and restores or auto-enables MetalRTX_Cinema on first v0.4.2 launch.
- (void)bootstrapAndScan;

/// Re-scans Documents/MetalRTX/packs/ for .mclpack folders.
- (void)rescanPacks;

/// Discovered packs (excludes Built-in, which is represented by packId == @"").
- (NSArray<MRTXPackInfo *> *)availablePacks;

/// Currently selected pack ID ("" = Built-in).
- (NSString *)activePackId;

/// Currently selected pack metadata (nil if Built-in).
- (MRTXPackInfo *)activePackInfo;

/// Currently selected profile name for the active pack (nil if Built-in).
- (NSString *)activeProfileName;

/// Current option values dictionary for the active pack.
- (NSDictionary<NSString *, id> *)activeOptionValues;

/// Status line for UI.
- (NSString *)statusText;
- (BOOL)isCompiling;
- (BOOL)hasError;

/// Register a callback invoked on the main queue whenever pack list or status changes.
- (void)setStatusHandler:(MRTXPackStatusBlock)handler;

/// Select active pack ("" = Built-in). Triggers async compile when device is known.
- (void)selectPackWithId:(NSString *)packId device:(id<MTLDevice>)device;

/// Apply a profile preset from manifest.json and recompile asynchronously if constants changed.
- (void)selectProfileNamed:(NSString *)profileName device:(id<MTLDevice>)device;

/// Reset active pack option overrides back to its default profile (High) / manifest defaults.
- (void)resetActivePackDefaultsWithDevice:(id<MTLDevice>)device;

/// Update a single option value. Uniform options update instantly; constant options recompile async.
- (void)setOptionId:(NSString *)optionId value:(id)value device:(id<MTLDevice>)device;

/// Called from render thread once MTLDevice is available so persisted/default pack compiles async.
- (void)ensureDeviceInitialized:(id<MTLDevice>)device;

/// Thread-safe snapshot of currently compiled active pack (nil = use built-in pipeline).
- (MRTXCompiledPack *)currentCompiledPack;

/// Fills customParams[0..31] from active pack's "uniform" options (lock-protected).
- (void)fillCustomUniformParams:(float *)outParams32;

/// Ensures intermediate pass textures and lazy 16-slot colortex0..15 ping-pong pool match (baseW, baseH).
- (BOOL)ensureTargetsForCompiledPack:(MRTXCompiledPack *)pack
                              device:(id<MTLDevice>)device
                               baseW:(NSUInteger)baseW
                               baseH:(NSUInteger)baseH
                         finalFormat:(MTLPixelFormat)finalFormat;

/// Safely resolves a bundled 2D/3D LUT texture by sampler name, or returns the safe 1x1 / 1x1x1 fallback.
- (id<MTLTexture>)resolveLUTForCompiledPack:(MRTXCompiledPack *)pack
                                samplerName:(NSString *)samplerName
                                   prefer3D:(BOOL)prefer3D;

@end

#endif /* MRTX_PACK_MANAGER_H */
