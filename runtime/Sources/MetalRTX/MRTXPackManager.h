#ifndef MRTX_PACK_MANAGER_H
#define MRTX_PACK_MANAGER_H

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Thread-safe append to <AppSandbox>/Documents/metalrtx_debug.txt.
void MRTXPackManagerLogDebug(NSString *line);

#ifdef __cplusplus
}
#endif

// Universal Native Metal `.mclpack` Loader & Async Compiler (v0.4.4).
// ARC-safety rule: NO @property names starting with copy/new/alloc/mutableCopy + [A-Z].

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
@property (nonatomic, strong) NSArray<NSString *> *profileOrder;
@property (nonatomic, strong) NSDictionary<NSString *, NSDictionary<NSString *, id> *> *profiles;
@property (nonatomic, strong) NSArray<MRTXPackOption *> *options;
@end

@interface MRTXCompiledPass : NSObject
@property (nonatomic, strong) NSString *name;
@property (nonatomic, strong) NSString *fragmentFunction;
@property (nonatomic, assign) float scale;
@property (nonatomic, strong) NSArray<NSString *> *inputNames;
@property (nonatomic, strong) NSString *outputName;
@property (nonatomic, assign) MTLPixelFormat outputPixelFormat;
@property (nonatomic, assign) BOOL isFinal;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipelineState;
@property (nonatomic, strong) id<MTLTexture> renderTargetTex;
@end

@interface MRTXCompiledPack : NSObject
@property (nonatomic, strong) MRTXPackInfo *info;
@property (nonatomic, strong) NSArray<MRTXCompiledPass *> *passes;
@property (nonatomic, assign) NSUInteger baseW;
@property (nonatomic, assign) NSUInteger baseH;
@property (nonatomic, assign) BOOL ready;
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

/// Ensures intermediate pass textures match (baseW, baseH) for the compiled pack.
- (BOOL)ensureTargetsForCompiledPack:(MRTXCompiledPack *)pack
                              device:(id<MTLDevice>)device
                               baseW:(NSUInteger)baseW
                               baseH:(NSUInteger)baseH
                         finalFormat:(MTLPixelFormat)finalFormat;

@end

#endif /* MRTX_PACK_MANAGER_H */
