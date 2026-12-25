// MetalCAS.mm — Lightweight standalone iOS Metal FidelityFX CAS Sharpener Tweak
// Designed for iOS 16+ (arm64) via LiveContainer Tweaks; coexists cleanly with other Metal tweaks.
// Config (auto-created & hot-reloaded every 2s): Documents/MetalCAS/config.txt
// Log: Documents/MetalCAS/metalcas.log

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#import <os/lock.h>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace {

struct CASParams {
    float sharpness;
    uint32_t width;
    uint32_t height;
    uint32_t _pad;
};

static const char *const kMetalCASShaderMSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct CASParams {
    float sharpness;
    uint width;
    uint height;
    uint _pad;
};

struct VSOut {
    float4 pos [[position]];
};

vertex VSOut metalcas_vs(uint vid [[vertex_id]]) {
    VSOut out;
    float2 p = float2((vid == 1) ? 3.0f : -1.0f, (vid == 2) ? 3.0f : -1.0f);
    out.pos = float4(p, 0.0f, 1.0f);
    return out;
}

fragment float4 metalcas_fs(VSOut in [[stage_in]],
                            texture2d<float, access::read> srcTex [[texture(0)]],
                            constant CASParams& params [[buffer(0)]]) {
    uint2 maxCoord = uint2(params.width > 0 ? params.width - 1 : 0,
                           params.height > 0 ? params.height - 1 : 0);
    uint2 p = min(uint2(in.pos.xy), maxCoord);

    uint2 pN = uint2(p.x, (p.y > 0) ? (p.y - 1) : 0);
    uint2 pS = uint2(p.x, min(p.y + 1, maxCoord.y));
    uint2 pW = uint2((p.x > 0) ? (p.x - 1) : 0, p.y);
    uint2 pE = uint2(min(p.x + 1, maxCoord.x), p.y);

    float4 e4 = srcTex.read(p);
    float3 e = e4.rgb;
    float3 b = srcTex.read(pN).rgb;
    float3 h = srcTex.read(pS).rgb;
    float3 d = srcTex.read(pW).rgb;
    float3 f = srcTex.read(pE).rgb;

    float3 mnRGB = min(min(min(d, e), min(f, b)), h);
    float3 mxRGB = max(max(max(d, e), max(f, b)), h);

    float3 rcpMRGB = 1.0f / max(mxRGB, float3(1e-5f));
    float3 ampRGB = saturate(min(mnRGB, 1.0f - mxRGB) * rcpMRGB);
    ampRGB = sqrt(ampRGB);

    float peak = -1.0f / mix(8.0f, 5.0f, saturate(params.sharpness));
    float3 wRGB = ampRGB * peak;

    float3 rcpWeightRGB = 1.0f / (1.0f + 4.0f * wRGB);
    float3 outRGB = saturate(((b + d + f + h) * wRGB + e) * rcpWeightRGB);
    return float4(outRGB, e4.a);
}
)MSL";

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static void *kAssocDrawableKey = &kAssocDrawableKey;

static std::atomic<bool> gEnabled{true};
static std::atomic<float> gSharpness{0.65f};
static std::atomic<bool> gHookAtPresent{false}; // false = commit (default), true = present
static std::atomic<uint64_t> gSharpenedFrames{0};
static CFAbsoluteTime gLastConfigCheck = 0.0;

static id<MTLDevice> gDevice = nil;
static id<MTLLibrary> gLibrary = nil;
static id<MTLFunction> gVertFn = nil;
static id<MTLFunction> gFragFn = nil;
static NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *gPSOCache = nil;
static id<MTLTexture> gScratchTex = nil;
static bool gLoggedFirstFrame = false;

static NSString *metalCASDir(void) {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = paths.firstObject ?: NSTemporaryDirectory();
    NSString *dir = [docs stringByAppendingPathComponent:@"MetalCAS"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir;
}

static void appendLog(NSString *msg) {
    @autoreleasepool {
        NSString *logPath = [metalCASDir() stringByAppendingPathComponent:@"metalcas.log"];
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], msg];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:logPath]) {
            [data writeToFile:logPath atomically:YES];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
            if (fh) {
                [fh seekToEndOfFile];
                [fh writeData:data];
                [fh closeFile];
            }
        }
    }
}

static void ensureAndReloadConfig(bool force) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!force && (now - gLastConfigCheck) < 2.0) {
        return;
    }
    gLastConfigCheck = now;

    @autoreleasepool {
        NSString *cfgPath = [metalCASDir() stringByAppendingPathComponent:@"config.txt"];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:cfgPath]) {
            NSString *defaultCfg =
                @"# MetalCAS Configuration (hot-reloaded every 2 seconds)\n"
                @"# enabled: 1 = on, 0 = off\n"
                @"enabled=1\n"
                @"# sharpness: 0.0 (off) to 1.0 (max). Recommended: 0.55 - 0.75\n"
                @"sharpness=0.65\n"
                @"# hook: commit (default, runs after shader tweaks) or present\n"
                @"hook=commit\n";
            [defaultCfg writeToFile:cfgPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }

        NSString *contents = [NSString stringWithContentsOfFile:cfgPath encoding:NSUTF8StringEncoding error:nil];
        if (!contents) return;

        bool enabled = true;
        float sharpness = 0.65f;
        bool hookPresent = false;

        NSArray<NSString *> *lines = [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        for (NSString *raw in lines) {
            NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (line.length == 0 || [line hasPrefix:@"#"]) continue;
            NSRange eq = [line rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;

            NSString *key = [[line substringToIndex:eq.location]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
            NSString *val = [[line substringFromIndex:eq.location + 1]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;

            if ([key isEqualToString:@"enabled"]) {
                enabled = ([val isEqualToString:@"1"] || [val isEqualToString:@"true"] || [val isEqualToString:@"yes"]);
            } else if ([key isEqualToString:@"sharpness"]) {
                float s = val.floatValue;
                if (std::isfinite(s)) {
                    sharpness = fminf(fmaxf(s, 0.0f), 1.0f);
                }
            } else if ([key isEqualToString:@"hook"]) {
                hookPresent = [val isEqualToString:@"present"];
            }
        }

        gEnabled.store(enabled, std::memory_order_relaxed);
        gSharpness.store(sharpness, std::memory_order_relaxed);
        gHookAtPresent.store(hookPresent, std::memory_order_relaxed);
    }
}

static id<MTLRenderPipelineState> getOrCreatePSO(id<MTLDevice> device, MTLPixelFormat fmt) {
    if (!device) return nil;

    if (gDevice != device) {
        gDevice = device;
        gLibrary = nil;
        gVertFn = nil;
        gFragFn = nil;
        gPSOCache = [NSMutableDictionary dictionary];
        gScratchTex = nil;
    }

    if (!gLibrary) {
        NSError *err = nil;
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        NSString *mslSource = [NSString stringWithUTF8String:kMetalCASShaderMSL];
        gLibrary = [device newLibraryWithSource:mslSource options:opts error:&err];
        if (!gLibrary || err) {
            appendLog([NSString stringWithFormat:@"Shader compile error: %@", err.localizedDescription ?: @"unknown"]);
            return nil;
        }
        gVertFn = [gLibrary newFunctionWithName:@"metalcas_vs"];
        gFragFn = [gLibrary newFunctionWithName:@"metalcas_fs"];
        if (!gVertFn || !gFragFn) {
            appendLog(@"Missing metalcas_vs / metalcas_fs entry points");
            return nil;
        }
    }

    NSNumber *key = @(static_cast<NSUInteger>(fmt));
    id<MTLRenderPipelineState> pso = gPSOCache[key];
    if (pso) return pso;

    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.label = @"MetalCAS.PSO";
    desc.vertexFunction = gVertFn;
    desc.fragmentFunction = gFragFn;
    desc.colorAttachments[0].pixelFormat = fmt;

    NSError *err = nil;
    pso = [device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!pso || err) {
        appendLog([NSString stringWithFormat:@"PSO creation error (fmt=%lu): %@",
                   (unsigned long)fmt, err.localizedDescription ?: @"unknown"]);
        return nil;
    }

    gPSOCache[key] = pso;
    return pso;
}

static id<MTLTexture> getOrCreateScratchTexture(id<MTLDevice> device, id<MTLTexture> dstTex) {
    if (gScratchTex &&
        gScratchTex.device == device &&
        gScratchTex.width == dstTex.width &&
        gScratchTex.height == dstTex.height &&
        gScratchTex.pixelFormat == dstTex.pixelFormat) {
        return gScratchTex;
    }

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:dstTex.pixelFormat
                                                                                  width:dstTex.width
                                                                                 height:dstTex.height
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageShaderRead;
    gScratchTex = [device newTextureWithDescriptor:td];
    gScratchTex.label = @"MetalCAS.Scratch";
    return gScratchTex;
}

static void applyMetalCAS(id<MTLCommandBuffer> cmdBuf, id<MTLDrawable> drawable) {
    ensureAndReloadConfig(false);
    if (!gEnabled.load(std::memory_order_relaxed)) return;

    float sharpness = gSharpness.load(std::memory_order_relaxed);
    if (sharpness <= 0.001f) return;
    if (!cmdBuf || !drawable) return;
    if (cmdBuf.status != MTLCommandBufferStatusNotEnqueued) return;
    if (![drawable conformsToProtocol:@protocol(CAMetalDrawable)]) return;

    id<CAMetalDrawable> metalDrawable = (id<CAMetalDrawable>)drawable;
    id<MTLTexture> dstTex = metalDrawable.texture;
    if (!dstTex) return;
    if (dstTex.width < 64 || dstTex.height < 64) return;
    if ((dstTex.usage & MTLTextureUsageRenderTarget) == 0) return;

    os_unfair_lock_lock(&gLock);
    @try {
        id<MTLDevice> device = cmdBuf.device ?: dstTex.device;
        id<MTLRenderPipelineState> pso = getOrCreatePSO(device, dstTex.pixelFormat);
        if (!pso) {
            os_unfair_lock_unlock(&gLock);
            return;
        }

        id<MTLTexture> scratch = getOrCreateScratchTexture(device, dstTex);
        if (!scratch) {
            os_unfair_lock_unlock(&gLock);
            return;
        }

        // 1. Copy final rendered drawable into private scratch texture
        id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
        if (!blit) {
            os_unfair_lock_unlock(&gLock);
            return;
        }
        blit.label = @"MetalCAS.Blit";
        [blit copyFromTexture:dstTex
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(dstTex.width, dstTex.height, 1)
                    toTexture:scratch
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];

        // 2. Run 1-pass FidelityFX CAS back into drawable.texture
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = dstTex;
        rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
        if (enc) {
            enc.label = @"MetalCAS.Pass";
            [enc setRenderPipelineState:pso];
            [enc setFragmentTexture:scratch atIndex:0];

            CASParams params;
            params.sharpness = sharpness;
            params.width = static_cast<uint32_t>(dstTex.width);
            params.height = static_cast<uint32_t>(dstTex.height);
            params._pad = 0;

            [enc setFragmentBytes:&params length:sizeof(params) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];

            uint64_t count = gSharpenedFrames.fetch_add(1, std::memory_order_relaxed) + 1;
            if (!gLoggedFirstFrame) {
                gLoggedFirstFrame = true;
                appendLog([NSString stringWithFormat:@"Active! First sharpened frame #%llu: %lux%lu fmt=%lu sharpness=%.2f hook=%s",
                           (unsigned long long)count,
                           (unsigned long)dstTex.width,
                           (unsigned long)dstTex.height,
                           (unsigned long)dstTex.pixelFormat,
                           sharpness,
                           gHookAtPresent.load(std::memory_order_relaxed) ? "present" : "commit"]);
            }
        }
    } @catch (NSException *ex) {
        appendLog([NSString stringWithFormat:@"Exception in applyMetalCAS: %@", ex.reason ?: @"unknown"]);
    }
    os_unfair_lock_unlock(&gLock);
}

// --- Saved original IMPs ---
using SetFramebufferOnlyIMP = void (*)(id, SEL, BOOL);
using NextDrawableIMP = id<CAMetalDrawable> (*)(id, SEL);
using PresentDrawableIMP = void (*)(id, SEL, id<MTLDrawable>);
using PresentDrawableAtTimeIMP = void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval);
using PresentDrawableAfterMinIMP = void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval);
using CommitIMP = void (*)(id, SEL);

static SetFramebufferOnlyIMP gOrigSetFramebufferOnly = nullptr;
static NextDrawableIMP gOrigNextDrawable = nullptr;
static PresentDrawableIMP gOrigPresentDrawable = nullptr;
static PresentDrawableAtTimeIMP gOrigPresentDrawableAtTime = nullptr;
static PresentDrawableAfterMinIMP gOrigPresentDrawableAfterMin = nullptr;
static CommitIMP gOrigCommit = nullptr;

static void hook_setFramebufferOnly(id self, SEL _cmd, BOOL framebufferOnly) {
    (void)framebufferOnly;
    if (gOrigSetFramebufferOnly) {
        gOrigSetFramebufferOnly(self, _cmd, NO);
    }
}

static id<CAMetalDrawable> hook_nextDrawable(id self, SEL _cmd) {
    CAMetalLayer *layer = (CAMetalLayer *)self;
    if (layer.framebufferOnly && gOrigSetFramebufferOnly) {
        gOrigSetFramebufferOnly(self, @selector(setFramebufferOnly:), NO);
    }
    return gOrigNextDrawable ? gOrigNextDrawable(self, _cmd) : nil;
}

static void handlePresentHook(id self, id<MTLDrawable> drawable) {
    if (!drawable) return;
    if (gHookAtPresent.load(std::memory_order_relaxed)) {
        applyMetalCAS((id<MTLCommandBuffer>)self, drawable);
    } else {
        objc_setAssociatedObject(self, kAssocDrawableKey, drawable, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void hook_presentDrawable(id self, SEL _cmd, id<MTLDrawable> drawable) {
    handlePresentHook(self, drawable);
    if (gOrigPresentDrawable) {
        gOrigPresentDrawable(self, _cmd, drawable);
    }
}

static void hook_presentDrawableAtTime(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval time) {
    handlePresentHook(self, drawable);
    if (gOrigPresentDrawableAtTime) {
        gOrigPresentDrawableAtTime(self, _cmd, drawable, time);
    }
}

static void hook_presentDrawableAfterMin(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval dur) {
    handlePresentHook(self, drawable);
    if (gOrigPresentDrawableAfterMin) {
        gOrigPresentDrawableAfterMin(self, _cmd, drawable, dur);
    }
}

static void hook_commit(id self, SEL _cmd) {
    id<MTLDrawable> drawable = objc_getAssociatedObject(self, kAssocDrawableKey);
    if (drawable) {
        objc_setAssociatedObject(self, kAssocDrawableKey, nil, OBJC_ASSOCIATION_ASSIGN);
        if (!gHookAtPresent.load(std::memory_order_relaxed)) {
            applyMetalCAS((id<MTLCommandBuffer>)self, drawable);
        }
    }
    if (gOrigCommit) {
        gOrigCommit(self, _cmd);
    }
}

static IMP swizzleMethod(Class cls, SEL sel, IMP replacement) {
    if (!cls) return nullptr;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return nullptr;
    const char *types = method_getTypeEncoding(m);
    IMP orig = method_getImplementation(m);
    if (class_addMethod(cls, sel, replacement, types)) {
        return orig;
    }
    return method_setImplementation(m, replacement);
}

// Priority 101 installs early so shader tweaks that load later wrap on top of commit,
// letting them render first and MetalCAS sharpen the final result right before driver commit.
__attribute__((constructor(101)))
static void MetalCASInit(void) {
    @autoreleasepool {
        ensureAndReloadConfig(true);

        Class layerCls = [CAMetalLayer class];
        gOrigSetFramebufferOnly = (SetFramebufferOnlyIMP)swizzleMethod(
            layerCls, @selector(setFramebufferOnly:), (IMP)hook_setFramebufferOnly);
        gOrigNextDrawable = (NextDrawableIMP)swizzleMethod(
            layerCls, @selector(nextDrawable), (IMP)hook_nextDrawable);

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            appendLog(@"Failed to get default MTLDevice");
            return;
        }
        id<MTLCommandQueue> q = [dev newCommandQueue];
        id<MTLCommandBuffer> cb = [q commandBuffer];
        Class cbCls = cb ? object_getClass(cb) : Nil;
        if (!cbCls) {
            appendLog(@"Failed to resolve concrete MTLCommandBuffer class");
            return;
        }

        gOrigPresentDrawable = (PresentDrawableIMP)swizzleMethod(
            cbCls, @selector(presentDrawable:), (IMP)hook_presentDrawable);
        gOrigPresentDrawableAtTime = (PresentDrawableAtTimeIMP)swizzleMethod(
            cbCls, @selector(presentDrawable:atTime:), (IMP)hook_presentDrawableAtTime);
        gOrigPresentDrawableAfterMin = (PresentDrawableAfterMinIMP)swizzleMethod(
            cbCls, @selector(presentDrawable:afterMinimumDuration:), (IMP)hook_presentDrawableAfterMin);
        gOrigCommit = (CommitIMP)swizzleMethod(
            cbCls, @selector(commit), (IMP)hook_commit);

        appendLog([NSString stringWithFormat:@"MetalCAS initialized on %@ (enabled=%d sharpness=%.2f hook=%s)",
                   NSStringFromClass(cbCls),
                   gEnabled.load(std::memory_order_relaxed) ? 1 : 0,
                   gSharpness.load(std::memory_order_relaxed),
                   gHookAtPresent.load(std::memory_order_relaxed) ? "present" : "commit"]);
    }
}

} // namespace
