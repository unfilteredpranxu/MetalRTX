// MetalRTXLogger.mm — Phase 0 1-Frame Metal Logger (non-jailbroken iOS/iPadOS)
//
// Architecture compliance:
//   - Zero Vibrant Visuals dependency.
//   - Non-jailbroken W^X safe: ONLY Objective-C method_exchangeImplementations
//     + fishhook for MTLCreateSystemDefaultDevice. NO Dobby, NO CydiaSubstrate,
//     NO inline ARM64 patching, NO JIT.
//   - Safe Metal logging: never retains dead MTLTexture/MTLBuffer/MTLDrawable
//     objects, never copies GPU buffers, caps recorded draws at 250/pass, and
//     stops heavy logging immediately after capturing 1 complete frame.

#import "MetalRTXLogger.h"
#include "Vendor/fishhook.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <ctime>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {

// ---------------------------------------------------------------------------
// Constants & Limits
// ---------------------------------------------------------------------------

constexpr size_t kMaxTrackedSlots = 32;
constexpr size_t kMaxRecordedDrawsPerPass = 250;
constexpr size_t kMaxPassesPerFrame = 128;
constexpr uint64_t kAutoTriggerPassThreshold = 15;
constexpr uint64_t kAutoTriggerFallbackPassThreshold = 45;

// Raw MTLGPUFamily values so code compiles identically on iOS 16 and iOS 17+ SDKs.
constexpr NSInteger kGPUFamilyApple7 = 1007;
constexpr NSInteger kGPUFamilyApple8 = 1008;
constexpr NSInteger kGPUFamilyApple9 = 1009;
constexpr NSInteger kGPUFamilyCommon3 = 3003;
constexpr NSInteger kGPUFamilyMac2 = 2002;

// ---------------------------------------------------------------------------
// Data Snapshot Structs (Pure value types — zero Metal object retention)
// ---------------------------------------------------------------------------

struct BufferBinding {
    uint32_t index = 0;
    uint64_t length = 0;
    uint64_t offset = 0;
    bool isBytes = false;
    bool bound = false;
};

struct TextureBinding {
    uint32_t index = 0;
    uint64_t width = 0;
    uint64_t height = 0;
    uint64_t depth = 0;
    uint64_t mipmapLevelCount = 0;
    NSUInteger textureType = 0;
    NSUInteger pixelFormat = 0;
    NSUInteger storageMode = 0;
    NSUInteger usage = 0;
    std::string label;
    bool bound = false;
};

struct AttachmentSnapshot {
    int32_t index = -1; // -1 for depth/stencil
    NSUInteger pixelFormat = 0;
    uint64_t width = 0;
    uint64_t height = 0;
    NSUInteger loadAction = 0;
    NSUInteger storeAction = 0;
    NSUInteger storageMode = 0;
    NSUInteger usage = 0;
    NSUInteger mipLevel = 0;
    NSUInteger slice = 0;
};

struct DrawSnapshot {
    uint32_t drawIndex = 0;
    bool isIndexed = false;
    NSUInteger primitiveType = 0;
    uint64_t count = 0; // vertexCount or indexCount
    NSUInteger indexType = 0;
    uint64_t instanceCount = 0;
    int64_t vertexStartOrBaseVertex = 0;
    uint64_t baseInstance = 0;
    std::string pipelineLabel;
    uint64_t pipelineHash = 0;
    std::vector<BufferBinding> vertexBuffers;
    std::vector<BufferBinding> fragmentBuffers;
    std::vector<TextureBinding> fragmentTextures;
};

struct PassSnapshot {
    uint32_t passIndex = 0;
    std::string commandBufferLabel;
    std::string encoderLabel;
    std::vector<AttachmentSnapshot> colorAttachments;
    bool hasDepth = false;
    AttachmentSnapshot depthAttachment;
    bool hasStencil = false;
    AttachmentSnapshot stencilAttachment;
    uint64_t totalDrawCalls = 0;
    std::vector<DrawSnapshot> draws;
};

struct ActiveEncoderState {
    size_t passVectorIndex = 0;
    std::string pipelineLabel;
    uint64_t pipelineHash = 0;
    BufferBinding vertexBuffers[kMaxTrackedSlots];
    BufferBinding fragmentBuffers[kMaxTrackedSlots];
    TextureBinding fragmentTextures[kMaxTrackedSlots];
};

struct DeviceMetadata {
    bool initialized = false;
    std::string name;
    bool apple7 = false;
    bool apple8 = false;
    bool apple9 = false;
    bool common3 = false;
    bool mac2 = false;
    bool metalFXSpatial = false;
    bool metalFXTemporal = false;
};

struct FrameDump {
    bool complete = false;
    std::string triggerReason;
    double timestampEpoch = 0.0;
    double drawableWidth = 0.0;
    double drawableHeight = 0.0;
    uint64_t totalDrawCalls = 0;
    DeviceMetadata device;
    std::vector<PassSnapshot> passes;
};

enum class CaptureState : int {
    Idle = 0,
    Armed = 1,
    Capturing = 2
};

// ---------------------------------------------------------------------------
// Global State — ZERO dynamic C++ global constructors
// ---------------------------------------------------------------------------
//
// Every C++ container, string/vector, mutex, atomic, or non-trivial struct is
// held in a function-local heap-allocated singleton. That guarantees this
// dylib has no dynamic global initializers at all, so __attribute__((constructor))
// (MetalRTXLoggerInit) is safe regardless of dyld initializer ordering.
//

struct ClassSelKey {
    uintptr_t cls;
    uintptr_t sel;
    bool operator==(const ClassSelKey &o) const { return cls == o.cls && sel == o.sel; }
};
struct ClassSelHash {
    size_t operator()(const ClassSelKey &k) const {
        uint64_t x = static_cast<uint64_t>(k.cls) ^ (static_cast<uint64_t>(k.sel) * 0x9E3779B97F4A7C15ULL);
        x ^= x >> 30;
        x *= 0xBF58476D1CE4E5B9ULL;
        x ^= x >> 27;
        x *= 0x94D049BB133111EBULL;
        x ^= x >> 31;
        return static_cast<size_t>(x);
    }
};

std::mutex &swizzleMutex() {
    static auto *v = new std::mutex();
    return *v;
}
std::unordered_map<ClassSelKey, IMP, ClassSelHash> &origImps() {
    static auto *v = new std::unordered_map<ClassSelKey, IMP, ClassSelHash>();
    return *v;
}
std::unordered_set<uintptr_t> &swizzledDeviceClasses() {
    static auto *v = new std::unordered_set<uintptr_t>();
    return *v;
}
std::unordered_set<uintptr_t> &swizzledQueueClasses() {
    static auto *v = new std::unordered_set<uintptr_t>();
    return *v;
}
std::unordered_set<uintptr_t> &swizzledCmdBufClasses() {
    static auto *v = new std::unordered_set<uintptr_t>();
    return *v;
}
std::unordered_set<uintptr_t> &swizzledEncoderClasses() {
    static auto *v = new std::unordered_set<uintptr_t>();
    return *v;
}

// Trivial C++ globals only (constant-initialized, no constructors).
bool g_cametalLayerSwizzled = false;
bool g_finalizeOnNextEmptyEncoders = false;

std::atomic<bool> &isCapturingFrame() {
    static auto *v = new std::atomic<bool>(false);
    return *v;
}
std::atomic<int> &captureState() {
    static auto *v = new std::atomic<int>(static_cast<int>(CaptureState::Idle));
    return *v;
}
std::atomic<bool> &autoCaptureDone() {
    static auto *v = new std::atomic<bool>(false);
    return *v;
}
std::atomic<bool> &manualCaptureRequested() {
    static auto *v = new std::atomic<bool>(false);
    return *v;
}
std::atomic<uint64_t> &lifetimePassCount() {
    static auto *v = new std::atomic<uint64_t>(0);
    return *v;
}
std::atomic<double> &drawableWidth() {
    static auto *v = new std::atomic<double>(0.0);
    return *v;
}
std::atomic<double> &drawableHeight() {
    static auto *v = new std::atomic<double>(0.0);
    return *v;
}

std::mutex &captureMutex() {
    static auto *v = new std::mutex();
    return *v;
}
DeviceMetadata &deviceMeta() {
    static auto *v = new DeviceMetadata();
    return *v;
}
FrameDump &currentFrame() {
    static auto *v = new FrameDump();
    return *v;
}
std::unordered_map<uintptr_t, ActiveEncoderState> &activeEncoders() {
    static auto *v = new std::unordered_map<uintptr_t, ActiveEncoderState>();
    return *v;
}

dispatch_queue_t g_ioQueue = nullptr;
__weak UIButton *g_dumpButton = nil;

// Saved original C function pointer from fishhook.
static id<MTLDevice> (*orig_MTLCreateSystemDefaultDevice)(void) = nullptr;

// ---------------------------------------------------------------------------
// String / Enum Helpers
// ---------------------------------------------------------------------------

uint64_t fnv1a64(const std::string &s, uint64_t seed = 14695981039346656037ULL) {
    uint64_t h = seed;
    for (unsigned char c : s) {
        h ^= c;
        h *= 1099511628211ULL;
    }
    return h;
}

uint64_t hashPipelineState(const void *ptr, const std::string &label) {
    uint64_t h = static_cast<uint64_t>(reinterpret_cast<uintptr_t>(ptr));
    h ^= h >> 33;
    h *= 0xFF51AFD7ED558CCDULL;
    h ^= h >> 33;
    h *= 0xC4CEB9FE1A85EC53ULL;
    h ^= h >> 33;
    if (!label.empty()) {
        h = fnv1a64(label, h);
    }
    return h;
}

NSString *toNSString(const std::string &s) {
    if (s.empty()) return @"";
    NSString *ns = [NSString stringWithUTF8String:s.c_str()];
    return ns ?: @"";
}

std::string fromNSString(NSString *s) {
    if (!s) return {};
    const char *utf8 = [s UTF8String];
    return utf8 ? std::string(utf8) : std::string{};
}

NSString *storageModeName(NSUInteger mode) {
    switch (mode) {
        case MTLStorageModeShared: return @"Shared";
        case 1: return @"Managed";
        case MTLStorageModePrivate: return @"Private";
        case MTLStorageModeMemoryless: return @"Memoryless";
        default: return [NSString stringWithFormat:@"MTLStorageMode(%lu)", (unsigned long)mode];
    }
}

NSString *loadActionName(NSUInteger action) {
    switch (action) {
        case MTLLoadActionDontCare: return @"DontCare";
        case MTLLoadActionLoad: return @"Load";
        case MTLLoadActionClear: return @"Clear";
        default: return [NSString stringWithFormat:@"MTLLoadAction(%lu)", (unsigned long)action];
    }
}

NSString *storeActionName(NSUInteger action) {
    switch (action) {
        case MTLStoreActionDontCare: return @"DontCare";
        case MTLStoreActionStore: return @"Store";
        case MTLStoreActionMultisampleResolve: return @"MultisampleResolve";
        case MTLStoreActionStoreAndMultisampleResolve: return @"StoreAndMultisampleResolve";
        case MTLStoreActionUnknown: return @"Unknown";
        case MTLStoreActionCustomSampleDepthStore: return @"CustomSampleDepthStore";
        default: return [NSString stringWithFormat:@"MTLStoreAction(%lu)", (unsigned long)action];
    }
}

NSString *primitiveTypeName(NSUInteger type) {
    switch (type) {
        case MTLPrimitiveTypePoint: return @"Point";
        case MTLPrimitiveTypeLine: return @"Line";
        case MTLPrimitiveTypeLineStrip: return @"LineStrip";
        case MTLPrimitiveTypeTriangle: return @"Triangle";
        case MTLPrimitiveTypeTriangleStrip: return @"TriangleStrip";
        default: return [NSString stringWithFormat:@"MTLPrimitiveType(%lu)", (unsigned long)type];
    }
}

NSString *indexTypeName(NSUInteger type) {
    switch (type) {
        case MTLIndexTypeUInt16: return @"UInt16";
        case MTLIndexTypeUInt32: return @"UInt32";
        default: return [NSString stringWithFormat:@"MTLIndexType(%lu)", (unsigned long)type];
    }
}

NSString *textureTypeName(NSUInteger type) {
    switch (type) {
        case MTLTextureType1D: return @"1D";
        case MTLTextureType1DArray: return @"1DArray";
        case MTLTextureType2D: return @"2D";
        case MTLTextureType2DArray: return @"2DArray";
        case MTLTextureType2DMultisample: return @"2DMultisample";
        case MTLTextureTypeCube: return @"Cube";
        case MTLTextureTypeCubeArray: return @"CubeArray";
        case MTLTextureType3D: return @"3D";
        case MTLTextureType2DMultisampleArray: return @"2DMultisampleArray";
        case MTLTextureTypeTextureBuffer: return @"TextureBuffer";
        default: return [NSString stringWithFormat:@"MTLTextureType(%lu)", (unsigned long)type];
    }
}

NSArray<NSString *> *textureUsageFlags(NSUInteger usage) {
    if (usage == MTLTextureUsageUnknown) return @[@"Unknown"];
    NSMutableArray<NSString *> *flags = [NSMutableArray array];
    if (usage & MTLTextureUsageShaderRead) [flags addObject:@"ShaderRead"];
    if (usage & MTLTextureUsageShaderWrite) [flags addObject:@"ShaderWrite"];
    if (usage & MTLTextureUsageRenderTarget) [flags addObject:@"RenderTarget"];
    if (usage & MTLTextureUsagePixelFormatView) [flags addObject:@"PixelFormatView"];
    return flags;
}

NSString *pixelFormatName(NSUInteger fmt) {
    switch (fmt) {
        case MTLPixelFormatInvalid: return @"Invalid";
        case MTLPixelFormatA8Unorm: return @"A8Unorm";
        case MTLPixelFormatR8Unorm: return @"R8Unorm";
        case MTLPixelFormatR8Unorm_sRGB: return @"R8Unorm_sRGB";
        case MTLPixelFormatR8Snorm: return @"R8Snorm";
        case MTLPixelFormatR8Uint: return @"R8Uint";
        case MTLPixelFormatR8Sint: return @"R8Sint";
        case MTLPixelFormatR16Unorm: return @"R16Unorm";
        case MTLPixelFormatR16Float: return @"R16Float";
        case MTLPixelFormatR16Uint: return @"R16Uint";
        case MTLPixelFormatRG8Unorm: return @"RG8Unorm";
        case MTLPixelFormatRG8Unorm_sRGB: return @"RG8Unorm_sRGB";
        case MTLPixelFormatRG8Snorm: return @"RG8Snorm";
        case MTLPixelFormatR32Uint: return @"R32Uint";
        case MTLPixelFormatR32Float: return @"R32Float";
        case MTLPixelFormatRG16Unorm: return @"RG16Unorm";
        case MTLPixelFormatRG16Float: return @"RG16Float";
        case MTLPixelFormatRGBA8Unorm: return @"RGBA8Unorm";
        case MTLPixelFormatRGBA8Unorm_sRGB: return @"RGBA8Unorm_sRGB";
        case MTLPixelFormatRGBA8Snorm: return @"RGBA8Snorm";
        case MTLPixelFormatRGBA8Uint: return @"RGBA8Uint";
        case MTLPixelFormatBGRA8Unorm: return @"BGRA8Unorm";
        case MTLPixelFormatBGRA8Unorm_sRGB: return @"BGRA8Unorm_sRGB";
        case MTLPixelFormatRGB10A2Unorm: return @"RGB10A2Unorm";
        case MTLPixelFormatRG11B10Float: return @"RG11B10Float";
        case MTLPixelFormatRGB9E5Float: return @"RGB9E5Float";
        case MTLPixelFormatBGR10A2Unorm: return @"BGR10A2Unorm";
        case MTLPixelFormatRG32Float: return @"RG32Float";
        case MTLPixelFormatRGBA16Unorm: return @"RGBA16Unorm";
        case MTLPixelFormatRGBA16Float: return @"RGBA16Float";
        case MTLPixelFormatRGBA32Float: return @"RGBA32Float";
        case MTLPixelFormatDepth16Unorm: return @"Depth16Unorm";
        case MTLPixelFormatDepth32Float: return @"Depth32Float";
        case MTLPixelFormatStencil8: return @"Stencil8";
        case MTLPixelFormatDepth32Float_Stencil8: return @"Depth32Float_Stencil8";
        case MTLPixelFormatX32_Stencil8: return @"X32_Stencil8";
        case 255: return @"Depth24Unorm_Stencil8";
        default: return [NSString stringWithFormat:@"MTLPixelFormat(%lu)", (unsigned long)fmt];
    }
}

// ---------------------------------------------------------------------------
// Safe Objective-C Swizzle Helpers (method_exchangeImplementations only)
// ---------------------------------------------------------------------------

static IMP getOrigImpImpl(id selfObj, SEL sel) {
    @try {
        try {
            Class cls = object_getClass(selfObj);
            uintptr_t selPtr = reinterpret_cast<uintptr_t>(sel);
            std::lock_guard<std::mutex> lock(swizzleMutex());
            auto &map = origImps();
            while (cls) {
                auto it = map.find(ClassSelKey{reinterpret_cast<uintptr_t>(cls), selPtr});
                if (it != map.end()) {
                    return it->second;
                }
                cls = class_getSuperclass(cls);
            }
        } catch (...) {
            NSLog(@"[MetalRTXLogger] getOrigImp caught C++ exception");
        }
    } @catch (NSException *ex) {
        NSLog(@"[MetalRTXLogger] getOrigImp caught NSException: %@", ex);
    }
    return nullptr;
}

IMP getOrigImp(id selfObj, SEL sel) noexcept {
    try {
        return getOrigImpImpl(selfObj, sel);
    } catch (...) {
        NSLog(@"[MetalRTXLogger] getOrigImp outer C++ exception");
        return nullptr;
    }
}

static bool swizzleInstanceMethodImpl(Class cls, SEL origSel, IMP newImp) {
    if (!cls || !origSel || !newImp) return false;
    @try {
        try {
            uintptr_t clsPtr = reinterpret_cast<uintptr_t>(cls);
            uintptr_t selPtr = reinterpret_cast<uintptr_t>(origSel);

            std::lock_guard<std::mutex> lock(swizzleMutex());
            auto &map = origImps();
            ClassSelKey key{clsPtr, selPtr};
            if (map.find(key) != map.end()) {
                return false; // Already swizzled on this exact class.
            }

            Method origMethod = class_getInstanceMethod(cls, origSel);
            if (!origMethod) {
                return false;
            }

            const char *types = method_getTypeEncoding(origMethod);
            IMP origImp = method_getImplementation(origMethod);
            if (!types || !origImp) {
                return false;
            }

            // If inherited from a superclass, materialize on `cls` so we do not mutate sibling subclasses.
            Class superCls = class_getSuperclass(cls);
            Method superMethod = superCls ? class_getInstanceMethod(superCls, origSel) : nullptr;
            if (origMethod == superMethod) {
                class_addMethod(cls, origSel, origImp, types);
                origMethod = class_getInstanceMethod(cls, origSel);
                if (!origMethod) {
                    return false;
                }
            }

            // Build a unique clean selector on `cls` and exchange via method_exchangeImplementations.
            NSString *cleanSel = [[NSString stringWithUTF8String:sel_getName(origSel)]
                                  stringByReplacingOccurrencesOfString:@":" withString:@"_"];
            NSString *swzName = [NSString stringWithFormat:@"__mrx_swz_%@_%lx",
                                 cleanSel, static_cast<unsigned long>(clsPtr)];
            SEL swzSel = sel_registerName([swzName UTF8String]);
            if (!class_addMethod(cls, swzSel, newImp, types)) {
                return false;
            }
            Method swzMethod = class_getInstanceMethod(cls, swzSel);
            if (!swzMethod) {
                return false;
            }

            // Record origImp before swapping; catch allocation failures so no
            // C++ exception ever crosses an Objective-C boundary.
            try {
                map[key] = origImp;
            } catch (...) {
                NSLog(@"[MetalRTXLogger] swizzleInstanceMethod: failed to record origImp for %s",
                      sel_getName(origSel));
                return false;
            }
            method_exchangeImplementations(origMethod, swzMethod);
            return true;
        } catch (...) {
            NSLog(@"[MetalRTXLogger] swizzleInstanceMethod caught C++ exception");
            return false;
        }
    } @catch (NSException *ex) {
        NSLog(@"[MetalRTXLogger] swizzleInstanceMethod caught NSException: %@", ex);
        return false;
    }
}

bool swizzleInstanceMethod(Class cls, SEL origSel, IMP newImp) noexcept {
    try {
        return swizzleInstanceMethodImpl(cls, origSel, newImp);
    } catch (...) {
        NSLog(@"[MetalRTXLogger] swizzleInstanceMethod outer C++ exception");
        return false;
    }
}

// ---------------------------------------------------------------------------
// Button Status Helper
// ---------------------------------------------------------------------------

void updateDumpButtonTitle(NSString *title) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIButton *btn = g_dumpButton;
        if (btn) {
            [btn setTitle:title forState:UIControlStateNormal];
        }
    });
}

// ---------------------------------------------------------------------------
// Serialization & Async File Output
// ---------------------------------------------------------------------------

NSDictionary *serializeAttachment(const AttachmentSnapshot &a, bool includeIndex) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:10];
    if (includeIndex) {
        d[@"index"] = @(a.index);
    }
    d[@"pixelFormat"] = pixelFormatName(a.pixelFormat);
    d[@"width"] = @(a.width);
    d[@"height"] = @(a.height);
    d[@"loadAction"] = loadActionName(a.loadAction);
    d[@"storeAction"] = storeActionName(a.storeAction);
    d[@"storageMode"] = storageModeName(a.storageMode);
    d[@"usage"] = textureUsageFlags(a.usage);
    if (includeIndex) {
        d[@"mipLevel"] = @(a.mipLevel);
        d[@"slice"] = @(a.slice);
    }
    return d;
}

void writeFrameDumpAsync(FrameDump &&dumpToWrite) {
    auto *heapDump = new FrameDump(std::move(dumpToWrite));
    dispatch_async(g_ioQueue, ^{
        std::unique_ptr<FrameDump> dumpPtr(heapDump);
        const FrameDump &dump = *dumpPtr;
        @autoreleasepool {
            NSMutableArray *passesArr = [NSMutableArray arrayWithCapacity:dump.passes.size()];
            for (const auto &p : dump.passes) {
                NSMutableArray *colorsArr = [NSMutableArray arrayWithCapacity:p.colorAttachments.size()];
                for (const auto &c : p.colorAttachments) {
                    [colorsArr addObject:serializeAttachment(c, true)];
                }

                NSMutableArray *drawsArr = [NSMutableArray arrayWithCapacity:p.draws.size()];
                for (const auto &dr : p.draws) {
                    NSMutableArray *vbArr = [NSMutableArray arrayWithCapacity:dr.vertexBuffers.size()];
                    for (const auto &b : dr.vertexBuffers) {
                        [vbArr addObject:@{
                            @"index": @(b.index),
                            @"length": @(b.length),
                            @"offset": @(b.offset),
                            @"isBytes": @(b.isBytes)
                        }];
                    }
                    NSMutableArray *fbArr = [NSMutableArray arrayWithCapacity:dr.fragmentBuffers.size()];
                    for (const auto &b : dr.fragmentBuffers) {
                        [fbArr addObject:@{
                            @"index": @(b.index),
                            @"length": @(b.length),
                            @"offset": @(b.offset),
                            @"isBytes": @(b.isBytes)
                        }];
                    }
                    NSMutableArray *ftArr = [NSMutableArray arrayWithCapacity:dr.fragmentTextures.size()];
                    for (const auto &t : dr.fragmentTextures) {
                        [ftArr addObject:@{
                            @"index": @(t.index),
                            @"width": @(t.width),
                            @"height": @(t.height),
                            @"depth": @(t.depth),
                            @"mipmapLevelCount": @(t.mipmapLevelCount),
                            @"textureType": textureTypeName(t.textureType),
                            @"pixelFormat": pixelFormatName(t.pixelFormat),
                            @"storageMode": storageModeName(t.storageMode),
                            @"usage": @(t.usage),
                            @"usageFlags": textureUsageFlags(t.usage),
                            @"label": toNSString(t.label)
                        }];
                    }

                    NSDictionary *drawDict = @{
                        @"drawIndex": @(dr.drawIndex),
                        @"isIndexed": @(dr.isIndexed),
                        @"primitiveType": primitiveTypeName(dr.primitiveType),
                        @"count": @(dr.count),
                        @"indexType": dr.isIndexed ? indexTypeName(dr.indexType) : [NSNull null],
                        @"instanceCount": @(dr.instanceCount),
                        @"vertexStartOrBaseVertex": @(dr.vertexStartOrBaseVertex),
                        @"baseInstance": @(dr.baseInstance),
                        @"pipeline": @{
                            @"label": toNSString(dr.pipelineLabel),
                            @"hash": [NSString stringWithFormat:@"0x%016llx", static_cast<unsigned long long>(dr.pipelineHash)]
                        },
                        @"vertexBuffers": vbArr,
                        @"fragmentBuffers": fbArr,
                        @"fragmentTextures": ftArr
                    };
                    [drawsArr addObject:drawDict];
                }

                NSDictionary *passDict = @{
                    @"passIndex": @(p.passIndex),
                    @"commandBufferLabel": toNSString(p.commandBufferLabel),
                    @"encoderLabel": toNSString(p.encoderLabel),
                    @"totalDrawCalls": @(p.totalDrawCalls),
                    @"recordedDrawCalls": @(p.draws.size()),
                    @"truncatedDraws": @(p.totalDrawCalls > p.draws.size()),
                    @"colorAttachments": colorsArr,
                    @"depthAttachment": p.hasDepth ? serializeAttachment(p.depthAttachment, false) : [NSNull null],
                    @"stencilAttachment": p.hasStencil ? serializeAttachment(p.stencilAttachment, false) : [NSNull null],
                    @"draws": drawsArr
                };
                [passesArr addObject:passDict];
            }

            NSDate *date = [NSDate dateWithTimeIntervalSince1970:dump.timestampEpoch];
            NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
            NSString *isoStr = [iso stringFromDate:date] ?: @"";

            NSBundle *bundle = [NSBundle mainBundle];
            NSString *bundleId = [bundle bundleIdentifier] ?: @"unknown";
            NSString *appVersion = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
            NSString *appBuild = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"unknown";

            NSDictionary *root = @{
                @"schemaVersion": @1,
                @"deviceName": toNSString(dump.device.name),
                @"gpuFamilies": @{
                    @"Apple7": @(dump.device.apple7),
                    @"Apple8": @(dump.device.apple8),
                    @"Apple9": @(dump.device.apple9),
                    @"Common3": @(dump.device.common3),
                    @"Mac2": @(dump.device.mac2),
                    @"MetalFX": @(dump.device.metalFXSpatial || dump.device.metalFXTemporal),
                    @"metalFXSpatial": @(dump.device.metalFXSpatial),
                    @"metalFXTemporal": @(dump.device.metalFXTemporal)
                },
                @"drawableSize": @{
                    @"width": @(dump.drawableWidth),
                    @"height": @(dump.drawableHeight)
                },
                @"totalRenderPasses": @(dump.passes.size()),
                @"totalDrawCalls": @(dump.totalDrawCalls),
                @"timestamp": isoStr,
                @"timestampEpoch": @(dump.timestampEpoch),
                @"appBundleId": bundleId,
                @"appVersion": appVersion,
                @"appBuild": appBuild,
                @"triggerReason": toNSString(dump.triggerReason),
                @"frameCaptureComplete": @(dump.complete),
                @"maxRecordedDrawsPerPass": @(kMaxRecordedDrawsPerPass),
                @"renderPasses": passesArr
            };

            NSError *jsonErr = nil;
            NSData *jsonData = [NSJSONSerialization dataWithJSONObject:root
                                                               options:NSJSONWritingPrettyPrinted
                                                                 error:&jsonErr];
            if (!jsonData || jsonErr) {
                NSLog(@"[MetalRTXLogger] JSON serialization failed: %@", jsonErr);
                updateDumpButtonTitle(@"Error");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    updateDumpButtonTitle(@"Dump Frame");
                });
                return;
            }

            NSArray<NSString *> *docPaths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
            NSString *docsDir = docPaths.firstObject;
            if (!docsDir) {
                NSLog(@"[MetalRTXLogger] NSDocumentDirectory unavailable");
                updateDumpButtonTitle(@"Error");
                return;
            }

            NSString *outPath = [docsDir stringByAppendingPathComponent:@"metal_frame_dump.json"];
            NSError *writeErr = nil;
            BOOL ok = [jsonData writeToFile:outPath options:NSDataWritingAtomic error:&writeErr];
            if (ok) {
                NSLog(@"[MetalRTXLogger] Saved %@ (%lu bytes, %lu passes, %llu draws, %.0fx%.0f)",
                      outPath,
                      (unsigned long)jsonData.length,
                      (unsigned long)dump.passes.size(),
                      (unsigned long long)dump.totalDrawCalls,
                      dump.drawableWidth,
                      dump.drawableHeight);
                updateDumpButtonTitle(@"Saved!");
            } else {
                NSLog(@"[MetalRTXLogger] Failed writing %@: %@", outPath, writeErr);
                updateDumpButtonTitle(@"Error");
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                updateDumpButtonTitle(@"Dump Frame");
            });
        }
    });
}

// Called with captureMutex() held.
void finalizeCaptureLocked(bool complete) {
    if (captureState().load(std::memory_order_relaxed) != static_cast<int>(CaptureState::Capturing)) {
        return;
    }
    isCapturingFrame().store(false, std::memory_order_release);
    captureState().store(static_cast<int>(CaptureState::Idle), std::memory_order_release);
    g_finalizeOnNextEmptyEncoders = false;
    activeEncoders().clear();

    currentFrame().complete = complete;
    if (currentFrame().device.name.empty() && deviceMeta().initialized) {
        currentFrame().device = deviceMeta();
    }
    if (currentFrame().drawableWidth <= 0.0 || currentFrame().drawableHeight <= 0.0) {
        currentFrame().drawableWidth = drawableWidth().load(std::memory_order_relaxed);
        currentFrame().drawableHeight = drawableHeight().load(std::memory_order_relaxed);
    }

    FrameDump finished = std::move(currentFrame());
    currentFrame() = FrameDump{};
    writeFrameDumpAsync(std::move(finished));
}

// Called with captureMutex() held.
void startCaptureLocked(const char *reason) {
    currentFrame() = FrameDump{};
    currentFrame().triggerReason = reason ? reason : "auto";
    currentFrame().timestampEpoch = [[NSDate date] timeIntervalSince1970];
    currentFrame().drawableWidth = drawableWidth().load(std::memory_order_relaxed);
    currentFrame().drawableHeight = drawableHeight().load(std::memory_order_relaxed);
    currentFrame().device = deviceMeta();
    activeEncoders().clear();
    g_finalizeOnNextEmptyEncoders = false;
    captureState().store(static_cast<int>(CaptureState::Capturing), std::memory_order_release);
    isCapturingFrame().store(true, std::memory_order_release);
    updateDumpButtonTitle(@"Capturing...");
}

void onFrameBoundaryPresent() {
    std::lock_guard<std::mutex> lock(captureMutex());
    CaptureState state = static_cast<CaptureState>(captureState().load(std::memory_order_relaxed));
    if (state == CaptureState::Capturing) {
        if (activeEncoders().empty()) {
            finalizeCaptureLocked(true);
        } else {
            g_finalizeOnNextEmptyEncoders = true;
        }
        return;
    }

    if (manualCaptureRequested().exchange(false, std::memory_order_acq_rel)) {
        captureState().store(static_cast<int>(CaptureState::Armed), std::memory_order_release);
        startCaptureLocked("manual");
        return;
    }

    if (!autoCaptureDone().load(std::memory_order_relaxed) &&
        lifetimePassCount().load(std::memory_order_relaxed) > kAutoTriggerPassThreshold) {
        autoCaptureDone().store(true, std::memory_order_release);
        startCaptureLocked("auto");
    }
}

void recordDrawLocked(id encoder,
                      bool isIndexed,
                      NSUInteger primitiveType,
                      uint64_t count,
                      NSUInteger indexType,
                      uint64_t instanceCount,
                      int64_t vertexStartOrBaseVertex,
                      uint64_t baseInstance) {
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)encoder));
    if (it == activeEncoders().end()) return;

    ActiveEncoderState &enc = it->second;
    if (enc.passVectorIndex >= currentFrame().passes.size()) return;

    PassSnapshot &pass = currentFrame().passes[enc.passVectorIndex];
    pass.totalDrawCalls++;
    currentFrame().totalDrawCalls++;

    if (pass.draws.size() >= kMaxRecordedDrawsPerPass) {
        return;
    }

    DrawSnapshot dr;
    dr.drawIndex = static_cast<uint32_t>(pass.draws.size());
    dr.isIndexed = isIndexed;
    dr.primitiveType = primitiveType;
    dr.count = count;
    dr.indexType = indexType;
    dr.instanceCount = instanceCount;
    dr.vertexStartOrBaseVertex = vertexStartOrBaseVertex;
    dr.baseInstance = baseInstance;
    dr.pipelineLabel = enc.pipelineLabel;
    dr.pipelineHash = enc.pipelineHash;

    for (size_t i = 0; i < kMaxTrackedSlots; ++i) {
        if (enc.vertexBuffers[i].bound) dr.vertexBuffers.push_back(enc.vertexBuffers[i]);
        if (enc.fragmentBuffers[i].bound) dr.fragmentBuffers.push_back(enc.fragmentBuffers[i]);
        if (enc.fragmentTextures[i].bound) dr.fragmentTextures.push_back(enc.fragmentTextures[i]);
    }
    pass.draws.push_back(std::move(dr));
}

// ---------------------------------------------------------------------------
// MetalFX Runtime Capability Probe (safe even without hard MetalFX symbols)
// ---------------------------------------------------------------------------

bool checkMetalFXScalerSupported(NSString *descriptorClassName, id<MTLDevice> device) {
    Class cls = NSClassFromString(descriptorClassName);
    if (!cls) return false;
    SEL sel = NSSelectorFromString(@"supportsDevice:");
    if (![cls respondsToSelector:sel]) return false;
    using SupportsDeviceFn = BOOL (*)(id, SEL, id<MTLDevice>);
    return reinterpret_cast<SupportsDeviceFn>(objc_msgSend)(cls, sel, device) == YES;
}

void captureDeviceMetadata(id<MTLDevice> device) {
    if (!device) return;
    std::lock_guard<std::mutex> lock(captureMutex());
    if (deviceMeta().initialized) return;

    deviceMeta().initialized = true;
    deviceMeta().name = fromNSString(device.name);
    if ([device respondsToSelector:@selector(supportsFamily:)]) {
        deviceMeta().apple7 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple7)];
        deviceMeta().apple8 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple8)];
        deviceMeta().apple9 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple9)];
        deviceMeta().common3 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyCommon3)];
        deviceMeta().mac2 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyMac2)];
    }
    deviceMeta().metalFXSpatial = checkMetalFXScalerSupported(@"MTLFXSpatialScalerDescriptor", device);
    deviceMeta().metalFXTemporal = checkMetalFXScalerSupported(@"MTLFXTemporalScalerDescriptor", device);

    NSLog(@"[MetalRTXLogger] Device: %s | Apple7=%d Apple8=%d Apple9=%d | MetalFX(Spatial=%d, Temporal=%d)",
          deviceMeta().name.c_str(),
          deviceMeta().apple7,
          deviceMeta().apple8,
          deviceMeta().apple9,
          deviceMeta().metalFXSpatial,
          deviceMeta().metalFXTemporal);
}

// ---------------------------------------------------------------------------
// Forward Declarations for Dynamic Class Registration
// ---------------------------------------------------------------------------

void registerDeviceClass(id<MTLDevice> device);
void registerCommandQueueClass(id<MTLCommandQueue> queue);
void registerCommandBufferClass(id<MTLCommandBuffer> cmdBuf);
void registerRenderEncoderClass(id<MTLRenderCommandEncoder> encoder);

// ---------------------------------------------------------------------------
// Swizzled RenderCommandEncoder Implementations
// ---------------------------------------------------------------------------

void mrx_setRenderPipelineState(id self, SEL _cmd, id<MTLRenderPipelineState> state) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::string label = state ? fromNSString(state.label) : std::string{};
        uint64_t hash = state ? hashPipelineState((__bridge const void *)state, label) : 0;
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != activeEncoders().end()) {
            it->second.pipelineLabel = std::move(label);
            it->second.pipelineHash = hash;
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLRenderPipelineState>)>(orig)(self, _cmd, state);
}

void trackBufferSlot(id self, bool isVertex, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index, bool isBytes, NSUInteger bytesLen) {
    if (!isCapturingFrame().load(std::memory_order_acquire) || index >= kMaxTrackedSlots) return;
    uint64_t len = isBytes ? static_cast<uint64_t>(bytesLen) : (buffer ? static_cast<uint64_t>(buffer.length) : 0);
    bool bound = isBytes ? (bytesLen > 0) : (buffer != nil);

    std::lock_guard<std::mutex> lock(captureMutex());
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (it == activeEncoders().end()) return;
    BufferBinding &slot = isVertex ? it->second.vertexBuffers[index] : it->second.fragmentBuffers[index];
    slot.index = static_cast<uint32_t>(index);
    slot.length = len;
    slot.offset = static_cast<uint64_t>(offset);
    slot.isBytes = isBytes;
    slot.bound = bound;
}

void mrx_setVertexBuffer(id self, SEL _cmd, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    trackBufferSlot(self, true, buffer, offset, index, false, 0);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
}

void mrx_setVertexBuffersRange(id self, SEL _cmd, const id<MTLBuffer> __unsafe_unretained *buffers, const NSUInteger *offsets, NSRange range) {
    if (isCapturingFrame().load(std::memory_order_acquire) && buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            trackBufferSlot(self, true, buffers[i], offsets[i], range.location + i, false, 0);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLBuffer> __unsafe_unretained *, const NSUInteger *, NSRange)>(orig)(self, _cmd, buffers, offsets, range);
}

void mrx_setVertexBufferOffset(id self, SEL _cmd, NSUInteger offset, NSUInteger index) {
    if (isCapturingFrame().load(std::memory_order_acquire) && index < kMaxTrackedSlots) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != activeEncoders().end() && it->second.vertexBuffers[index].bound) {
            it->second.vertexBuffers[index].offset = static_cast<uint64_t>(offset);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, NSUInteger, NSUInteger)>(orig)(self, _cmd, offset, index);
}

void mrx_setVertexBytes(id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger index) {
    trackBufferSlot(self, true, nil, 0, index, true, length);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const void *, NSUInteger, NSUInteger)>(orig)(self, _cmd, bytes, length, index);
}

void mrx_setFragmentBuffer(id self, SEL _cmd, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    trackBufferSlot(self, false, buffer, offset, index, false, 0);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
}

void mrx_setFragmentBuffersRange(id self, SEL _cmd, const id<MTLBuffer> __unsafe_unretained *buffers, const NSUInteger *offsets, NSRange range) {
    if (isCapturingFrame().load(std::memory_order_acquire) && buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            trackBufferSlot(self, false, buffers[i], offsets[i], range.location + i, false, 0);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLBuffer> __unsafe_unretained *, const NSUInteger *, NSRange)>(orig)(self, _cmd, buffers, offsets, range);
}

void mrx_setFragmentBufferOffset(id self, SEL _cmd, NSUInteger offset, NSUInteger index) {
    if (isCapturingFrame().load(std::memory_order_acquire) && index < kMaxTrackedSlots) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != activeEncoders().end() && it->second.fragmentBuffers[index].bound) {
            it->second.fragmentBuffers[index].offset = static_cast<uint64_t>(offset);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, NSUInteger, NSUInteger)>(orig)(self, _cmd, offset, index);
}

void mrx_setFragmentBytes(id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger index) {
    trackBufferSlot(self, false, nil, 0, index, true, length);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const void *, NSUInteger, NSUInteger)>(orig)(self, _cmd, bytes, length, index);
}

void trackFragmentTexture(id self, id<MTLTexture> tex, NSUInteger index) {
    if (!isCapturingFrame().load(std::memory_order_acquire) || index >= kMaxTrackedSlots) return;

    TextureBinding snap;
    snap.index = static_cast<uint32_t>(index);
    if (tex) {
        snap.bound = true;
        snap.width = static_cast<uint64_t>(tex.width);
        snap.height = static_cast<uint64_t>(tex.height);
        snap.depth = static_cast<uint64_t>(tex.depth);
        snap.mipmapLevelCount = static_cast<uint64_t>(tex.mipmapLevelCount);
        snap.textureType = static_cast<NSUInteger>(tex.textureType);
        snap.pixelFormat = static_cast<NSUInteger>(tex.pixelFormat);
        snap.storageMode = static_cast<NSUInteger>(tex.storageMode);
        snap.usage = static_cast<NSUInteger>(tex.usage);
        snap.label = fromNSString(tex.label);
    } else {
        snap.bound = false;
    }

    std::lock_guard<std::mutex> lock(captureMutex());
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (it == activeEncoders().end()) return;
    it->second.fragmentTextures[index] = std::move(snap);
}

void mrx_setFragmentTexture(id self, SEL _cmd, id<MTLTexture> texture, NSUInteger index) {
    trackFragmentTexture(self, texture, index);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLTexture>, NSUInteger)>(orig)(self, _cmd, texture, index);
}

void mrx_setFragmentTexturesRange(id self, SEL _cmd, const id<MTLTexture> __unsafe_unretained *textures, NSRange range) {
    if (isCapturingFrame().load(std::memory_order_acquire) && textures) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            trackFragmentTexture(self, textures[i], range.location + i);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLTexture> __unsafe_unretained *, NSRange)>(orig)(self, _cmd, textures, range);
}

void mrx_drawPrimitives(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger vertexStart, NSUInteger vertexCount) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(primitiveType), vertexCount, 0, 1, static_cast<int64_t>(vertexStart), 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger)>(orig)(self, _cmd, primitiveType, vertexStart, vertexCount);
}

void mrx_drawPrimitivesInst(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger vertexStart, NSUInteger vertexCount, NSUInteger instanceCount) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(primitiveType), vertexCount, 0, instanceCount, static_cast<int64_t>(vertexStart), 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger)>(orig)(self, _cmd, primitiveType, vertexStart, vertexCount, instanceCount);
}

void mrx_drawPrimitivesInstBase(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger vertexStart, NSUInteger vertexCount, NSUInteger instanceCount, NSUInteger baseInstance) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(primitiveType), vertexCount, 0, instanceCount, static_cast<int64_t>(vertexStart), baseInstance);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger)>(orig)(self, _cmd, primitiveType, vertexStart, vertexCount, instanceCount, baseInstance);
}

void mrx_drawIndexed(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger indexCount, MTLIndexType indexType, id<MTLBuffer> indexBuffer, NSUInteger indexBufferOffset) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(primitiveType), indexCount, static_cast<NSUInteger>(indexType), 1, 0, 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger)>(orig)(self, _cmd, primitiveType, indexCount, indexType, indexBuffer, indexBufferOffset);
}

void mrx_drawIndexedInst(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger indexCount, MTLIndexType indexType, id<MTLBuffer> indexBuffer, NSUInteger indexBufferOffset, NSUInteger instanceCount) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(primitiveType), indexCount, static_cast<NSUInteger>(indexType), instanceCount, 0, 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, primitiveType, indexCount, indexType, indexBuffer, indexBufferOffset, instanceCount);
}

void mrx_drawIndexedInstBase(id self, SEL _cmd, MTLPrimitiveType primitiveType, NSUInteger indexCount, MTLIndexType indexType, id<MTLBuffer> indexBuffer, NSUInteger indexBufferOffset, NSUInteger instanceCount, NSInteger baseVertex, NSUInteger baseInstance) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(primitiveType), indexCount, static_cast<NSUInteger>(indexType), instanceCount, static_cast<int64_t>(baseVertex), baseInstance);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger, NSInteger, NSUInteger)>(orig)(self, _cmd, primitiveType, indexCount, indexType, indexBuffer, indexBufferOffset, instanceCount, baseVertex, baseInstance);
}

void mrx_endEncoding(id self, SEL _cmd) {
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != activeEncoders().end()) {
            size_t idx = it->second.passVectorIndex;
            if (idx < currentFrame().passes.size() && currentFrame().passes[idx].encoderLabel.empty()) {
                NSString *lbl = [static_cast<id<MTLRenderCommandEncoder>>(self) label];
                if (lbl) currentFrame().passes[idx].encoderLabel = fromNSString(lbl);
            }
            activeEncoders().erase(it);
        }
        if ((g_finalizeOnNextEmptyEncoders && activeEncoders().empty()) ||
            (currentFrame().passes.size() >= kMaxPassesPerFrame && activeEncoders().empty())) {
            finalizeCaptureLocked(g_finalizeOnNextEmptyEncoders);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL)>(orig)(self, _cmd);
}

// ---------------------------------------------------------------------------
// Swizzled CommandBuffer Implementations
// ---------------------------------------------------------------------------

void captureAttachment(AttachmentSnapshot &out, MTLRenderPassAttachmentDescriptor *att, int32_t index) {
    out.index = index;
    id<MTLTexture> tex = att.texture;
    if (tex) {
        out.pixelFormat = static_cast<NSUInteger>(tex.pixelFormat);
        out.width = static_cast<uint64_t>(tex.width);
        out.height = static_cast<uint64_t>(tex.height);
        out.storageMode = static_cast<NSUInteger>(tex.storageMode);
        out.usage = static_cast<NSUInteger>(tex.usage);
    }
    out.loadAction = static_cast<NSUInteger>(att.loadAction);
    out.storeAction = static_cast<NSUInteger>(att.storeAction);
    out.mipLevel = static_cast<NSUInteger>(att.level);
    out.slice = static_cast<NSUInteger>(att.slice);
}

id<MTLRenderCommandEncoder> mrx_renderCommandEncoderWithDescriptor(id self, SEL _cmd, MTLRenderPassDescriptor *descriptor) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLRenderCommandEncoder> encoder =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(orig)(self, _cmd, descriptor);
    if (!encoder) return nil;

    registerRenderEncoderClass(encoder);

    uint64_t passCount = lifetimePassCount().fetch_add(1, std::memory_order_relaxed) + 1;

    // Fallback auto-trigger if presentDrawable: has not been observed after many passes.
    if (!autoCaptureDone().load(std::memory_order_relaxed) &&
        passCount > kAutoTriggerFallbackPassThreshold &&
        captureState().load(std::memory_order_relaxed) == static_cast<int>(CaptureState::Idle)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        if (!autoCaptureDone().load(std::memory_order_relaxed) &&
            captureState().load(std::memory_order_relaxed) == static_cast<int>(CaptureState::Idle)) {
            autoCaptureDone().store(true, std::memory_order_release);
            startCaptureLocked("auto_fallback");
        }
    }

    if (isCapturingFrame().load(std::memory_order_acquire) && descriptor) {
        std::lock_guard<std::mutex> lock(captureMutex());
        if (captureState().load(std::memory_order_relaxed) == static_cast<int>(CaptureState::Capturing) &&
            currentFrame().passes.size() < kMaxPassesPerFrame) {
            PassSnapshot pass;
            pass.passIndex = static_cast<uint32_t>(currentFrame().passes.size());
            pass.commandBufferLabel = fromNSString([static_cast<id<MTLCommandBuffer>>(self) label]);
            pass.encoderLabel = fromNSString(encoder.label);

            for (NSUInteger i = 0; i < 8; ++i) {
                MTLRenderPassColorAttachmentDescriptor *ca = descriptor.colorAttachments[i];
                if (ca && ca.texture) {
                    AttachmentSnapshot snap;
                    captureAttachment(snap, ca, static_cast<int32_t>(i));
                    pass.colorAttachments.push_back(std::move(snap));
                }
            }
            if (descriptor.depthAttachment && descriptor.depthAttachment.texture) {
                pass.hasDepth = true;
                captureAttachment(pass.depthAttachment, descriptor.depthAttachment, -1);
            }
            if (descriptor.stencilAttachment && descriptor.stencilAttachment.texture) {
                pass.hasStencil = true;
                captureAttachment(pass.stencilAttachment, descriptor.stencilAttachment, -1);
            }

            size_t vecIdx = currentFrame().passes.size();
            currentFrame().passes.push_back(std::move(pass));

            ActiveEncoderState state;
            state.passVectorIndex = vecIdx;
            activeEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)encoder)] = std::move(state);
        }
    }

    return encoder;
}

void mrx_presentDrawable(id self, SEL _cmd, id<MTLDrawable> drawable) {
    onFrameBoundaryPresent();
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDrawable>)>(orig)(self, _cmd, drawable);
}

void mrx_presentDrawableAtTime(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval presentationTime) {
    onFrameBoundaryPresent();
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval)>(orig)(self, _cmd, drawable, presentationTime);
}

void mrx_presentDrawableAfterMinDuration(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval duration) {
    onFrameBoundaryPresent();
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval)>(orig)(self, _cmd, drawable, duration);
}

// ---------------------------------------------------------------------------
// Swizzled CommandQueue & Device Implementations
// ---------------------------------------------------------------------------

id<MTLCommandBuffer> mrx_commandBuffer(id self, SEL _cmd) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLCommandBuffer> cb = reinterpret_cast<id<MTLCommandBuffer> (*)(id, SEL)>(orig)(self, _cmd);
    if (cb) registerCommandBufferClass(cb);
    return cb;
}

id<MTLCommandBuffer> mrx_commandBufferUnretained(id self, SEL _cmd) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLCommandBuffer> cb = reinterpret_cast<id<MTLCommandBuffer> (*)(id, SEL)>(orig)(self, _cmd);
    if (cb) registerCommandBufferClass(cb);
    return cb;
}

id<MTLCommandQueue> mrx_newCommandQueue(id self, SEL _cmd) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLCommandQueue> q = reinterpret_cast<id<MTLCommandQueue> (*)(id, SEL)>(orig)(self, _cmd);
    if (q) registerCommandQueueClass(q);
    return q;
}

id<MTLCommandQueue> mrx_newCommandQueueMax(id self, SEL _cmd, NSUInteger maxCount) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLCommandQueue> q = reinterpret_cast<id<MTLCommandQueue> (*)(id, SEL, NSUInteger)>(orig)(self, _cmd, maxCount);
    if (q) registerCommandQueueClass(q);
    return q;
}

// ---------------------------------------------------------------------------
// Swizzled CAMetalLayer Implementation
// ---------------------------------------------------------------------------

id<CAMetalDrawable> mrx_nextDrawable(id self, SEL _cmd) {
    CAMetalLayer *layer = static_cast<CAMetalLayer *>(self);
    if (layer && layer.device) {
        registerDeviceClass(layer.device);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<CAMetalDrawable> drawable = reinterpret_cast<id<CAMetalDrawable> (*)(id, SEL)>(orig)(self, _cmd);
    if (drawable && drawable.texture) {
        drawableWidth().store(static_cast<double>(drawable.texture.width), std::memory_order_relaxed);
        drawableHeight().store(static_cast<double>(drawable.texture.height), std::memory_order_relaxed);
    } else if (layer) {
        CGSize sz = layer.drawableSize;
        if (sz.width > 0.0 && sz.height > 0.0) {
            drawableWidth().store(sz.width, std::memory_order_relaxed);
            drawableHeight().store(sz.height, std::memory_order_relaxed);
        }
    }
    return drawable;
}

// ---------------------------------------------------------------------------
// Runtime Class Registration (no hardcoded AGXG* private names)
// ---------------------------------------------------------------------------

void registerCAMetalLayer() {
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (g_cametalLayerSwizzled) return;
        g_cametalLayerSwizzled = true;
    }
    Class cls = [CAMetalLayer class];
    if (cls) {
        swizzleInstanceMethod(cls, @selector(nextDrawable), reinterpret_cast<IMP>(mrx_nextDrawable));
    }
}

void registerDeviceClass(id<MTLDevice> device) {
    if (!device) return;
    captureDeviceMetadata(device);
    Class cls = object_getClass(device);
    if (!cls) return;
    uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (!swizzledDeviceClasses().insert(ptr).second) return;
    }
    swizzleInstanceMethod(cls, @selector(newCommandQueue), reinterpret_cast<IMP>(mrx_newCommandQueue));
    swizzleInstanceMethod(cls, @selector(newCommandQueueWithMaxCommandBufferCount:), reinterpret_cast<IMP>(mrx_newCommandQueueMax));
    NSLog(@"[MetalRTXLogger] Swizzled MTLDevice runtime class: %s", class_getName(cls));
}

void registerCommandQueueClass(id<MTLCommandQueue> queue) {
    if (!queue) return;
    Class cls = object_getClass(queue);
    if (!cls) return;
    uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (!swizzledQueueClasses().insert(ptr).second) return;
    }
    swizzleInstanceMethod(cls, @selector(commandBuffer), reinterpret_cast<IMP>(mrx_commandBuffer));
    swizzleInstanceMethod(cls, @selector(commandBufferWithUnretainedReferences), reinterpret_cast<IMP>(mrx_commandBufferUnretained));
    NSLog(@"[MetalRTXLogger] Swizzled MTLCommandQueue runtime class: %s", class_getName(cls));
}

void registerCommandBufferClass(id<MTLCommandBuffer> cmdBuf) {
    if (!cmdBuf) return;
    Class cls = object_getClass(cmdBuf);
    if (!cls) return;
    uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (!swizzledCmdBufClasses().insert(ptr).second) return;
    }
    swizzleInstanceMethod(cls, @selector(renderCommandEncoderWithDescriptor:), reinterpret_cast<IMP>(mrx_renderCommandEncoderWithDescriptor));
    swizzleInstanceMethod(cls, @selector(presentDrawable:), reinterpret_cast<IMP>(mrx_presentDrawable));
    swizzleInstanceMethod(cls, @selector(presentDrawable:atTime:), reinterpret_cast<IMP>(mrx_presentDrawableAtTime));
    swizzleInstanceMethod(cls, @selector(presentDrawable:afterMinimumDuration:), reinterpret_cast<IMP>(mrx_presentDrawableAfterMinDuration));
    NSLog(@"[MetalRTXLogger] Swizzled MTLCommandBuffer runtime class: %s", class_getName(cls));
}

void registerRenderEncoderClass(id<MTLRenderCommandEncoder> encoder) {
    if (!encoder) return;
    Class cls = object_getClass(encoder);
    if (!cls) return;
    uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (!swizzledEncoderClasses().insert(ptr).second) return;
    }
    swizzleInstanceMethod(cls, @selector(setRenderPipelineState:), reinterpret_cast<IMP>(mrx_setRenderPipelineState));
    swizzleInstanceMethod(cls, @selector(setVertexBuffer:offset:atIndex:), reinterpret_cast<IMP>(mrx_setVertexBuffer));
    swizzleInstanceMethod(cls, @selector(setVertexBuffers:offsets:withRange:), reinterpret_cast<IMP>(mrx_setVertexBuffersRange));
    swizzleInstanceMethod(cls, @selector(setVertexBufferOffset:atIndex:), reinterpret_cast<IMP>(mrx_setVertexBufferOffset));
    swizzleInstanceMethod(cls, @selector(setVertexBytes:length:atIndex:), reinterpret_cast<IMP>(mrx_setVertexBytes));
    swizzleInstanceMethod(cls, @selector(setFragmentBuffer:offset:atIndex:), reinterpret_cast<IMP>(mrx_setFragmentBuffer));
    swizzleInstanceMethod(cls, @selector(setFragmentBuffers:offsets:withRange:), reinterpret_cast<IMP>(mrx_setFragmentBuffersRange));
    swizzleInstanceMethod(cls, @selector(setFragmentBufferOffset:atIndex:), reinterpret_cast<IMP>(mrx_setFragmentBufferOffset));
    swizzleInstanceMethod(cls, @selector(setFragmentBytes:length:atIndex:), reinterpret_cast<IMP>(mrx_setFragmentBytes));
    swizzleInstanceMethod(cls, @selector(setFragmentTexture:atIndex:), reinterpret_cast<IMP>(mrx_setFragmentTexture));
    swizzleInstanceMethod(cls, @selector(setFragmentTextures:withRange:), reinterpret_cast<IMP>(mrx_setFragmentTexturesRange));
    swizzleInstanceMethod(cls, @selector(drawPrimitives:vertexStart:vertexCount:), reinterpret_cast<IMP>(mrx_drawPrimitives));
    swizzleInstanceMethod(cls, @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:), reinterpret_cast<IMP>(mrx_drawPrimitivesInst));
    swizzleInstanceMethod(cls, @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:), reinterpret_cast<IMP>(mrx_drawPrimitivesInstBase));
    swizzleInstanceMethod(cls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:), reinterpret_cast<IMP>(mrx_drawIndexed));
    swizzleInstanceMethod(cls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:), reinterpret_cast<IMP>(mrx_drawIndexedInst));
    swizzleInstanceMethod(cls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:), reinterpret_cast<IMP>(mrx_drawIndexedInstBase));
    swizzleInstanceMethod(cls, @selector(endEncoding), reinterpret_cast<IMP>(mrx_endEncoding));
    NSLog(@"[MetalRTXLogger] Swizzled MTLRenderCommandEncoder runtime class: %s", class_getName(cls));
}

// ---------------------------------------------------------------------------
// fishhook Replacement for MTLCreateSystemDefaultDevice
// ---------------------------------------------------------------------------

static id<MTLDevice> mrx_MTLCreateSystemDefaultDevice(void) {
    id<MTLDevice> (*fn)(void) = orig_MTLCreateSystemDefaultDevice;
    if (!fn) {
        fn = reinterpret_cast<id<MTLDevice> (*)(void)>(dlsym(RTLD_NEXT, "MTLCreateSystemDefaultDevice"));
    }
    if (!fn) return nil;
    id<MTLDevice> device = fn();
    if (device) {
        registerDeviceClass(device);
    }
    return device;
}

} // namespace

// ---------------------------------------------------------------------------
// Unobtrusive Top-Right UIKit "Dump Frame" Button
// ---------------------------------------------------------------------------

@interface MRXDumpButtonTarget : NSObject
+ (instancetype)shared;
- (void)onDumpTapped:(UIButton *)sender;
@end

@implementation MRXDumpButtonTarget
+ (instancetype)shared {
    static MRXDumpButtonTarget *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[MRXDumpButtonTarget alloc] init];
    });
    return instance;
}

- (void)onDumpTapped:(UIButton *)sender {
    MetalRTXLoggerRequestCapture();
}
@end

static UIWindow *findActiveKeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return nil;

    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive &&
                ws.activationState != UISceneActivationStateForegroundInactive) {
                continue;
            }
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow && !w.hidden) return w;
            }
            for (UIWindow *w in ws.windows) {
                if (!w.hidden) return w;
            }
        }
    }
    return nil;
}

static void installDumpButtonWithRetry(int remainingAttempts) {
    if (g_dumpButton != nil || remainingAttempts <= 0) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (g_dumpButton != nil) return;
        UIWindow *window = findActiveKeyWindow();
        if (!window) {
            installDumpButtonWithRetry(remainingAttempts - 1);
            return;
        }

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        [btn setTitle:@"Dump Frame" forState:UIControlStateNormal];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
        btn.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.65];
        btn.layer.cornerRadius = 6.0;
        btn.layer.borderWidth = 0.75;
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
        btn.layer.zPosition = 9999.0;
        btn.alpha = 0.80;
        [btn addTarget:[MRXDumpButtonTarget shared]
                action:@selector(onDumpTapped:)
      forControlEvents:UIControlEventTouchUpInside];

        [window addSubview:btn];
        UILayoutGuide *safe = window.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [btn.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6.0],
            [btn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10.0],
            [btn.widthAnchor constraintEqualToConstant:78.0],
            [btn.heightAnchor constraintEqualToConstant:26.0]
        ]];

        g_dumpButton = btn;
        NSLog(@"[MetalRTXLogger] Installed top-right Dump Frame button");
    });
}

// ---------------------------------------------------------------------------
// Public C API & Constructor Entrypoint
// ---------------------------------------------------------------------------

extern "C" void MetalRTXLoggerRequestCapture(void) {
    manualCaptureRequested().store(true, std::memory_order_release);
    updateDumpButtonTitle(@"Armed...");
    NSLog(@"[MetalRTXLogger] Manual frame capture armed");
}

__attribute__((constructor))
static void MetalRTXLoggerInit(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @autoreleasepool {
            g_ioQueue = dispatch_queue_create("com.metalrtx.logger.io", DISPATCH_QUEUE_SERIAL);
            registerCAMetalLayer();

            struct rebinding rebs[1] = {
                {
                    "MTLCreateSystemDefaultDevice",
                    reinterpret_cast<void *>(mrx_MTLCreateSystemDefaultDevice),
                    reinterpret_cast<void **>(&orig_MTLCreateSystemDefaultDevice)
                }
            };
            int rc = rebind_symbols(rebs, 1);
            NSLog(@"[MetalRTXLogger] Initialized (fishhook rc=%d, auto trigger >%llu passes)",
                  rc,
                  static_cast<unsigned long long>(kAutoTriggerPassThreshold));

            installDumpButtonWithRetry(15);
        }
    });
}
